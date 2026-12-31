require 'digest'
require 'etc'
require_relative 'files'

module UG
  DATA_ROOTS = { 'state' => '.local/state/ug-data/', 'cache' => '.cache/ug-data/' }.freeze

  module Paths
    MAX_PATH = 4096
    MAX_NAME = 255
    CONTROL = /[\p{Cc}\p{Cf}]/.freeze
    ROOT_RE = /\A\/[A-Za-z0-9._-]+(?:\/[A-Za-z0-9._-]+)*\z/.freeze
    READ_CHUNK = 65_536

    module_function

    def under?(path, root)
      path == root || path.start_with?("#{root}/")
    end

    def overlap?(one, two)
      under?(one, two) || under?(two, one)
    end

    def under_any?(rel, names)
      folded = Files.fold(rel)
      Array(names).any? { |name| name.is_a?(String) && !name.empty? && under?(folded, Files.fold(name)) }
    end

    def plain_relative?(value)
      relative_problem(value).nil?
    end

    def relative_problem(value)
      return :shape unless value.is_a?(String) && !value.empty? && value.valid_encoding?
      return :shape if value.bytesize > MAX_PATH || value.strip.empty? || CONTROL.match?(value)
      return :shape if value.start_with?('/', ' ') || value.end_with?('/', ' ')
      parts_problem(value.split('/', -1))
    end

    def parts_problem(parts)
      return :shape if parts.empty? || parts.any? { |part| part.empty? || part == '.' || part == '..' || part.bytesize > MAX_NAME }
      :reserved if parts.any? { |part| Files.reserved?(part) }
    end

    def plain_absolute?(value)
      return false unless value.is_a?(String) && !value.empty? && value.valid_encoding?
      return false if value.bytesize > MAX_PATH || CONTROL.match?(value)
      return false unless value == (File.expand_path(value) rescue nil)
      value.split('/', -1)[1..-1].all? { |part| !part.empty? && part.bytesize <= MAX_NAME }
    end

    def safe_root?(value)
      value.is_a?(String) && ROOT_RE.match?(value) && (value.split('/') & %w[. ..]).empty?
    end

    def name_problem(name)
      return :control unless name.is_a?(String) && name.valid_encoding? && !CONTROL.match?(name)
      :reserved if Files.reserved?(name)
    end

    def dir_problem(path, st, uids:, mode: nil, mask: nil, acl: false, real: false)
      return :missing unless st
      return :not_folder if st.symlink? || !st.directory?
      return :owner if uids && !Array(uids).include?(st.uid)
      return :open if mask && (st.mode & mask) != 0
      return :mode if mode && (st.mode & 0o777) != mode
      return :acl if acl && Files.acl_allows?(path)
      return :realpath if real && real_path(path) != path
    end

    def file_problem(_path, st, uid: Process.euid, mode: nil, max: nil, hardlink: false)
      return :missing unless st
      return :not_file if st.symlink? || !st.file?
      return :owner if !uid.nil? && st.uid != uid
      return :hardlink if hardlink && st.nlink > 1
      return :mode if mode && (st.mode & 0o777) != mode
      return :large if max && st.size > max
    end

    def installed_owner(root)
      st = Files.lstat(path = File.join(root, 'owner'))
      yield 'settings', "#{path} is missing; run ug-setup" unless st
      yield 'unsafe', "#{path} must be a plain folder" unless st.directory?
      yield 'unsafe', "#{path} must have no link in its path" unless real_path(path) == path
      yield 'unsafe', "#{path} must have mode 700" unless (st.mode & 0o7777) == 0o700
      yield 'unsafe', "#{path} has an access list that gives extra rights" if Files.acl_allows?(path)
      not_owner = "#{path} must belong to the owner of the Mac"
      owner = (Etc.getpwuid(st.uid) rescue nil)
      yield 'settings', "#{path} belongs to a user that does not exist" unless owner
      stage = (Etc.getpwnam('_ugstage') rescue nil)
      yield 'unsafe', not_owner if %w[root _ugstage].include?(owner.name) || owner.uid.zero? || stage&.uid == owner.uid
      home = Files.lstat(owner.dir)
      yield 'unsafe', "#{path} does not belong to a regular account" unless home&.directory? && home.uid == owner.uid
      [owner.uid, stage&.uid]
    end

    def chain_problem(path, uids:, acl: true, sticky: true)
      parts, current, allowed = path.to_s.split('/')[1..-1] || [], '', Array(uids)
      parts[0...-1].each do |part|
        current += "/#{part}"
        st = Files.lstat(current, Errno::EACCES, Errno::ELOOP)
        return [:missing, current, nil] unless st
        return [:not_folder, current, st] if st.symlink? || !st.directory?
        open = (st.mode & 0o022) != 0
        return [:open, current, st] if open && !(allowed.include?(st.uid) && sticky && (st.mode & 0o1000) != 0)
        return [:owner, current, st] if !open && !allowed.include?(st.uid)
        return [:acl, current, st] if acl && Files.acl_allows?(current)
      end
      nil
    end

    def real_path(path)
      File.realpath(path) rescue nil
    end

    def problem!(error, reason, path, st = nil)
      error.call(reason, path, st) if reason && error
      raise Files::Unsafe, "#{reason}: #{path}" if reason
    end

    def walk(root, names: false, hardlink: false, validate: nil, error: nil, prefix: '', &block)
      Dir.children(root).sort.each do |name|
        rel, path = prefix.empty? ? name : "#{prefix}/#{name}", File.join(root, name)
        problem!(error, :missing, path) unless (st = Files.lstat(path))
        problem!(error, (name_problem(name) if names), path, st)
        problem!(error, :link, path, st) if st.symlink?
        problem!(error, :special, path, st) unless st.directory? || st.file?
        problem!(error, :hardlink, path, st) if hardlink && st.file? && st.nlink > 1
        problem!(error, validate&.call(rel, path, st), path, st)
        yield rel, path, st if block
        walk(path, names: names, hardlink: hardlink, validate: validate,
             error: error, prefix: rel, &block) if st.directory?
      end
    end

    def verify_private_tree!(root, error: nil)
      problem!(error, dir_problem(root, st = Files.lstat(root), uids: [Process.euid], mode: 0o700, acl: true), root, st)
      validate = lambda do |_rel, path, st|
        next dir_problem(path, st, uids: [Process.euid], mode: 0o700, acl: true) if st.directory?
        bad = file_problem(path, st, uid: Process.euid, hardlink: true) ||
              ((st.mode & 0o7000) == 0 && [0o400, 0o500].include?(st.mode & 0o777) ? nil : :mode)
        bad || (Files.acl_allows?(path) ? :acl : nil)
      end
      walk(root, names: true, validate: validate, error: error)
      true
    end

    def digest(root, error: nil)
      sha = Digest::SHA256.new
      walk(root, hardlink: true, error: error) do |rel, path, st|
        head = "#{st.directory? ? 'd' : 'f'} #{rel.bytesize}:#{rel} #{st.mode & 0o777}"
        tail = st.directory? ? '' : " #{checked_stream(path, lst: st, error: error).join(' ')}"
        sha.update("#{head}#{tail}\n")
      end
      sha.hexdigest
    end

    def same_item?(one, two, from_source: false)
      sa, sb = Files.lstat(one), Files.lstat(two)
      return false unless sa && sb && sa.ftype == sb.ftype &&
                          (sa.directory? || (sa.file? && sa.nlink == 1 && sb.nlink == 1))
      if sa.directory?
        return false unless (sb.mode & 0o777) == (from_source ? 0o755 : sa.mode & 0o777)
        return false unless (ea = Dir.children(one).sort!) == Dir.children(two).sort!
        ea.all? { |n| same_item?(File.join(one, n), File.join(two, n), from_source: from_source) }
      else
        return false unless sb.mode & 0o777 == (from_source ? readonly_mode(sa) : sa.mode & 0o777) && sa.size == sb.size
        File.open(two, Files::READ) do |b|
          return false unless Files.unchanged?(sb, b.stat)
          buffer = String.new
          checked_stream(one, lst: sa, digest: nil) { |part| return false unless b.read(part.length, buffer) == part }
          Files.unchanged?(sb, Files.lstat(two))
        end
      end
    rescue SystemCallError, Files::Unsafe
      false
    end

    def ensure_dir!(path, mode, uid: nil, gid: nil, error: nil)
      bad = (st = Files.lstat(path)) && dir_problem(path, st, uids: [uid || Process.euid], acl: true)
      bad ||= :mode if st && (st.mode & 0o7777) != mode
      problem!(error, bad, path, st)
      return path if st
      Dir.mkdir(path, mode)
      File.chmod(mode, path)
      File.chown(uid, gid, path) if uid && gid
      path
    end

    def checked_stream(source, lst: nil, max_bytes: nil, expected_size: nil, expected_sha: nil, digest: Digest::SHA256.new,
                       src_uid: nil, src_gid: nil, src_mode: nil, before_read: nil, error: nil)
      problem!(error, :missing, source) unless (before = lst || Files.lstat(source))

      problem!(error, :not_file, source, before) if before.symlink? || !before.file?
      problem!(error, :owner, source, before) if src_uid && before.uid != src_uid || src_gid && before.gid != src_gid
      problem!(error, :mode, source, before) if src_mode && (before.mode & 0o777) != src_mode
      problem!(error, :large, source, before) if max_bytes && before.size > max_bytes
      size, buffer = 0, String.new
      File.open(source, File::RDONLY | File::NOFOLLOW) do |inp|
        problem!(error, :changed, source, before) unless (st = inp.stat).file? && Files.unchanged?(before, st)
        inp.binmode
        before_read&.call
        while inp.read(READ_CHUNK, buffer)
          size += buffer.bytesize
          problem!(error, :size, source, before) if expected_size && size > expected_size
          problem!(error, :large, source, before) if max_bytes && size > max_bytes
          digest&.update(buffer)
          yield buffer if block_given?
        end
      end
      after = Files.lstat(source)
      problem!(error, :changed, source, before) unless Files.unchanged?(before, after) && before.size == size
      problem!(error, :size, source, before) if expected_size && size != expected_size
      hex = digest&.hexdigest
      problem!(error, :sha, source, before) if expected_sha && hex != expected_sha
      [size, hex]
    end

    def open_copy!(dst, error)
      File.open(dst, File::WRONLY | File::CREAT | File::EXCL | File::NOFOLLOW, 0o600)
    rescue Errno::EEXIST
      problem!(error, :exists, dst)
    end

    def copy_file(src, dst, mode:, **opts)
      out, done = nil, false
      checked_stream(src, **opts,
        digest: (opts[:expected_sha] ? Digest::SHA256.new : nil),
        before_read: -> { out = open_copy!(dst, opts[:error]) }) do |buffer|
        yield buffer if block_given?
        out.write(buffer)
      end
      out.fsync if out.flush
      done = true if File.chmod(mode, dst)
    ensure
      out&.close rescue nil
      (File.unlink(dst) rescue nil) if out && !done
    end

    def copy_item(root, rel, dst_root, dst_rel, private: false, error: nil)
      src, dst = File.join(root, rel), File.join(dst_root, dst_rel)
      make_copy_parents(dst_root, dst_rel, private, error)
      st = Files.lstat(src)
      problem!(error, st.nil? ? :missing : :link, src, st) if st.nil? || st.symlink?
      problem!(error, st.directory? ? nil : (st.file? ? (st.nlink > 1 ? :hardlink : nil) : :special), src, st)
      if st.file?
        copy_file(src, dst, mode: readonly_mode(st, private), error: error)
      else
        copy_dir!(dst, private, error)
        walk(src, names: true, hardlink: true, error: error) do |child_rel, path, child_st|
          target = File.join(dst, child_rel)
          next copy_dir!(target, private, error) if child_st.directory?
          copy_file(path, target, mode: readonly_mode(child_st, private), error: error)
        end
      end
      dst
    end

    def copy_dir!(dst, private, error)
      mode = private ? 0o700 : 0o755
      existing = Files.lstat(dst)
      problem!(error, :parent, dst, existing) if existing && !existing.directory?
      Dir.mkdir(dst, mode) unless existing
      File.chmod(mode, dst)
    end

    def readonly_mode(st, private = false)
      exec = (st.mode & 0o111) != 0
      private ? (exec ? 0o500 : 0o400) : (exec ? 0o555 : 0o444)
    end

    def make_copy_parents(root, rel, private, error)
      current = root
      rel.split('/')[0...-1].each do |part|
        current = File.join(current, part)
        next copy_dir!(current, private, error) unless (st = Files.lstat(current))
        bad = private ? dir_problem(current, st, uids: [Process.euid], mode: 0o700, acl: true) : !st.directory?
        problem!(error, bad && :parent, current, st)
      end
    end
  end
end
