require 'digest'
require 'etc'
require 'json'
require_relative 'files'

module UG
  module Paths
    MAX_PATH = 4096
    MAX_NAME = 255
    CONTROL = /[\p{Cc}\p{Cf}]/.freeze
    ROOT_RE = /\A\/[A-Za-z0-9._-]+(?:\/[A-Za-z0-9._-]+)*\z/.freeze
    READ_CHUNK = 65_536

    module_function

    def fold(value)
      Files.fold(value)
    end

    def under?(path, root)
      path == root || path.start_with?("#{root}/")
    end

    def overlap?(one, two)
      under?(one, two) || under?(two, one)
    end

    def same_or_nested_path?(one, two)
      overlap?(File.expand_path(one), File.expand_path(two))
    rescue ArgumentError
      false
    end

    def under_any?(rel, names)
      folded = fold(rel)
      Array(names).any? do |name|
        next false unless name.is_a?(String) && !name.empty?
        under?(folded, fold(name))
      end
    end

    def plain_relative?(value)
      relative_problem(value).nil?
    end

    def relative_problem(value)
      return :shape unless value.is_a?(String) && !value.empty? && value.valid_encoding?
      return :shape if value.bytesize > MAX_PATH || value.strip.empty? || CONTROL.match?(value)
      return :shape if value.start_with?('/', ' ') || value.end_with?('/', ' ')
      parts = value.split('/', -1)
      return :shape if parts.any? { |part| part.empty? || part == '.' || part == '..' || part.bytesize > MAX_NAME }
      return :reserved if parts.any? { |part| Files.reserved?(part) }
      nil
    rescue ArgumentError
      :shape
    end

    def plain_part?(part)
      !part.empty? && part != '.' && part != '..' && part.bytesize <= MAX_NAME && !Files.reserved?(part)
    end

    def plain_absolute?(value)
      return false unless value.is_a?(String) && !value.empty? && value.valid_encoding?
      return false if value.bytesize > MAX_PATH || CONTROL.match?(value)
      return false unless value.start_with?('/') && value != '/' && !value.end_with?('/')
      return false unless value == File.expand_path(value)
      value.split('/', -1)[1..-1].all? { |part| !part.empty? && part.bytesize <= MAX_NAME }
    rescue ArgumentError
      false
    end

    def safe_root?(value)
      return false unless value.is_a?(String) && ROOT_RE.match?(value)
      parts = value.split('/', -1)[1..-1]
      !parts.nil? && !parts.empty? && parts.all? { |part| part != '.' && part != '..' }
    end

    def name_problem(name)
      return :control unless name.is_a?(String) && !CONTROL.match?(name)
      return :reserved if Files.reserved?(name)
      nil
    rescue ArgumentError
      :control
    end

    def dir_problem(path, st, uids:, mode: nil, mask: nil, acl: false, real: false)
      return :missing unless st
      return :not_folder if st.symlink? || !st.directory?
      return :owner if uids && !Array(uids).include?(st.uid)
      return :open if mask && (st.mode & mask) != 0
      return :mode if mode && (st.mode & 0o777) != mode
      return :acl if acl && Files.acl_allows?(path)
      return :realpath if real && real_path(path) != path
      nil
    end

    def file_problem(_path, st, uid: Process.euid, mode: nil, max: nil, hardlink: false)
      return :missing unless st
      return :not_file if st.symlink? || !st.file?
      return :owner if !uid.nil? && st.uid != uid
      return :hardlink if hardlink && st.nlink > 1
      return :mode if mode && (st.mode & 0o777) != mode
      return :large if max && st.size > max
      nil
    end

    def installed_owner(root)
      path = File.join(root, 'owner')
      st = Files.lstat(path)
      yield 'settings', "#{path} is missing; run ug-setup" unless st
      yield 'unsafe', "#{path} must be a plain folder" unless st.directory?
      yield 'unsafe', "#{path} must have no link in its path" unless real_path(path) == path
      yield 'unsafe', "#{path} must have mode 700" unless (st.mode & 0o7777) == 0o700
      yield 'unsafe', "#{path} has an access list that gives extra rights" if Files.acl_allows?(path)
      not_owner = "#{path} must belong to the owner of the Mac"
      yield 'unsafe', not_owner if st.uid.zero?
      begin
        owner = Etc.getpwuid(st.uid)
      rescue ArgumentError
        owner = nil
      end
      yield 'settings', "#{path} belongs to a user that does not exist" unless owner
      stage = begin
        Etc.getpwnam('_ugstage')
      rescue ArgumentError
        nil
      end
      yield 'unsafe', not_owner if %w[root _ugstage].include?(owner.name) || owner.uid.zero? || stage&.uid == owner.uid
      home = Files.lstat(owner.dir)
      yield 'unsafe', "#{path} does not belong to a regular account" unless home&.directory? && home.uid == owner.uid
      [owner.uid, stage&.uid]
    end

    def chain_problem(path, uids:, acl: true, sticky: true)
      parts = path.to_s.split('/')
      parts.shift
      current = ''
      allowed = Array(uids)
      parts[0...-1].each do |part|
        current += "/#{part}"
        st = Files.lstat(current, Errno::EACCES, Errno::ELOOP)
        return [:missing, current, nil] unless st
        return [:not_folder, current, st] if st.symlink? || !st.directory?
        if (st.mode & 0o022) != 0
          ok = allowed.include?(st.uid) && sticky && (st.mode & 0o1000) != 0
          return [:open, current, st] unless ok
        elsif !allowed.include?(st.uid)
          return [:owner, current, st]
        end
        return [:acl, current, st] if acl && Files.acl_allows?(current)
      end
      nil
    end

    def check_dir!(path, st = Files.lstat(path), uids:, mode: nil, mask: nil, acl: false, real: false, error: nil)
      bad = dir_problem(path, st, uids: uids, mode: mode, mask: mask, acl: acl, real: real)
      problem!(error, bad, path, st) if bad
      st
    end

    def check_file!(path, st = Files.lstat(path), uid: Process.euid, mode: nil, max: nil, hardlink: false, error: nil)
      bad = file_problem(path, st, uid: uid, mode: mode, max: max, hardlink: hardlink)
      problem!(error, bad, path, st) if bad
      st
    end

    def real_path(path)
      File.realpath(path)
    rescue SystemCallError
      nil
    end

    def problem!(error, reason, path, st = nil)
      error.call(reason, path, st) if error
      raise Files::Unsafe, "#{reason}: #{path}"
    end

    def walk(root, names: false, hardlink: false, validate: nil, error: nil, &block)
      walk_dir(root, '', names, hardlink, validate, error, &block)
    end

    def walk_dir(dir, prefix, names, hardlink, validate, error, &block)
      Dir.entries(dir).sort.each do |name|
        next if name == '.' || name == '..'
        rel = prefix.empty? ? name : "#{prefix}/#{name}"
        path = File.join(dir, name)
        st = Files.lstat(path)
        problem!(error, :missing, path) unless st
        if names
          bad = name_problem(name)
          problem!(error, bad, path, st) if bad
        end
        if st.symlink?
          problem!(error, :link, path, st)
        elsif st.directory? || st.file?
          problem!(error, :hardlink, path, st) if hardlink && st.file? && st.nlink > 1
          bad = validate&.call(rel, path, st)
          problem!(error, bad, path, st) if bad
          yield rel, path, st if block
          walk_dir(path, rel, names, hardlink, validate, error, &block) if st.directory?
        else
          problem!(error, :special, path, st)
        end
      end
    end

    def verify_private_tree!(root, error: nil)
      st = Files.lstat(root)
      bad = dir_problem(root, st, uids: [Process.euid], mode: 0o700, acl: true)
      problem!(error, bad, root, st) if bad
      validate = lambda do |_rel, path, st|
        if st.directory?
          dir_problem(path, st, uids: [Process.euid], mode: 0o700, acl: true)
        elsif st.uid != Process.euid
          :owner
        elsif st.nlink != 1
          :hardlink
        elsif !((st.mode & 0o7000) == 0 && [0o400, 0o500].include?(st.mode & 0o777))
          :mode
        elsif Files.acl_allows?(path)
          :acl
        end
      end
      walk(root, names: true, validate: validate, error: error) { |_rel, _path, _st| nil }
      true
    end

    def digest(root, error: nil)
      sha = Digest::SHA256.new
      walk(root, hardlink: true, error: error) do |rel, path, st|
        if st.directory?
          sha.update("d #{rel.bytesize}:#{rel} #{st.mode & 0o777}\n")
        elsif st.file?
          file_sha = Digest::SHA256.new
          File.open(path, 'rb') do |file|
            buffer = ''
            file_sha.update(buffer) while file.read(READ_CHUNK, buffer)
          end
          sha.update("f #{rel.bytesize}:#{rel} #{st.mode & 0o777} #{st.size} #{file_sha.hexdigest}\n")
        end
      end
      sha.hexdigest
    end

    def same_item?(one, two, from_source: false)
      sa = Files.lstat(one)
      sb = Files.lstat(two)
      return false unless sa && sb
      if sa.directory?
        return false unless sb.directory? && !sb.symlink?
        expected = from_source ? 0o755 : (sa.mode & 0o777)
        return false unless (sb.mode & 0o777) == expected
        ea = Dir.entries(one).sort.reject { |n| n == '.' || n == '..' }
        eb = Dir.entries(two).sort.reject { |n| n == '.' || n == '..' }
        return false unless ea == eb
        ea.all? { |n| same_item?(File.join(one, n), File.join(two, n), from_source: from_source) }
      elsif sa.file?
        return false unless sb.file? && !sb.symlink?
        return false if sa.nlink > 1 || sb.nlink > 1
        expected = if from_source
                     (sa.mode & 0o111) != 0 ? 0o555 : 0o444
                   else
                     sa.mode & 0o777
                   end
        return false unless (sb.mode & 0o777) == expected
        return false unless sa.size == sb.size
        File.open(one, 'rb') do |a|
          File.open(two, 'rb') do |b|
            while (chunk = a.read(READ_CHUNK))
              return false unless b.read(chunk.bytesize) == chunk
            end
            return false unless b.read(1).nil?
          end
        end
        true
      else
        false
      end
    rescue SystemCallError
      false
    end

    def ensure_dir!(path, mode, uid: nil, gid: nil, error: nil)
      owner = uid || Process.euid
      st = Files.lstat(path)
      if st
        bad = dir_problem(path, st, uids: [owner], acl: true)
        bad ||= :mode if (st.mode & 0o7777) != mode
        problem!(error, bad, path, st) if bad
        return path
      end
      Dir.mkdir(path, mode)
      File.chmod(mode, path)
      File.chown(uid, gid, path) if uid && gid
      path
    end

    def checked_stream(source, lst: nil, max_bytes: nil, expected_size: nil, expected_sha: nil, digest: Digest::SHA256.new,
                       src_uid: nil, src_gid: nil, src_mode: nil, before_read: nil, error: nil)
      before = lst || Files.lstat(source)
      problem!(error, :missing, source) unless before
      problem!(error, :not_file, source, before) if before.symlink? || !before.file?
      problem!(error, :owner, source, before) if src_uid && before.uid != src_uid
      problem!(error, :owner, source, before) if src_gid && before.gid != src_gid
      problem!(error, :mode, source, before) if src_mode && (before.mode & 0o777) != src_mode
      problem!(error, :large, source, before) if max_bytes && before.size > max_bytes
      size = 0
      File.open(source, File::RDONLY | File::NOFOLLOW) do |inp|
        st = inp.stat
        unless st.file? && Files.unchanged?(before, st)
          problem!(error, :changed, source, before)
        end
        inp.binmode
        before_read&.call
        buffer = String.new
        while inp.read(READ_CHUNK, buffer)
          size += buffer.bytesize
          problem!(error, :size, source, before) if expected_size && size > expected_size
          problem!(error, :large, source, before) if max_bytes && size > max_bytes
          digest&.update(buffer)
          yield buffer if block_given?
        end
      end
      after = Files.lstat(source)
      unchanged = Files.unchanged?(before, after) && before.size == size
      problem!(error, :changed, source, before) unless unchanged
      problem!(error, :owner, source, after) if src_uid && after.uid != src_uid
      problem!(error, :owner, source, after) if src_gid && after.gid != src_gid
      problem!(error, :mode, source, after) if src_mode && (after.mode & 0o777) != src_mode
      problem!(error, :size, source, before) if expected_size && size != expected_size
      hex = digest&.hexdigest
      problem!(error, :sha, source, before) if expected_sha && hex != expected_sha
      [size, hex]
    end

    def digest_file(path, lst: nil, max_bytes: nil, error: nil)
      checked_stream(path, lst: lst, max_bytes: max_bytes, error: error)
    end

    def copy_stream(source, out_io, expected_size:, expected_sha: nil, max_bytes: nil,
                    src_uid: nil, src_gid: nil, src_mode: nil, error: nil)
      checked_stream(source, max_bytes: max_bytes, expected_size: expected_size, expected_sha: expected_sha,
                     src_uid: src_uid, src_gid: src_gid, src_mode: src_mode, error: error) do |buffer|
        out_io.write(buffer)
      end.first
    end

    def copy_file(src, dst, mode:, uid: nil, gid: nil, expected_sha: nil, expected_size: nil, lst: nil,
                  max_bytes: nil, src_uid: nil, src_gid: nil, src_mode: nil, error: nil)
      out = nil
      created = false
      done = false
      begin
        _size, hex = checked_stream(src, lst: lst, max_bytes: max_bytes, expected_size: expected_size, expected_sha: expected_sha,
                                    digest: (Digest::SHA256.new if expected_sha || !block_given?),
                                    src_uid: src_uid, src_gid: src_gid, src_mode: src_mode, error: error,
                                    before_read: lambda do
                                      out = begin
                                        File.open(dst, File::WRONLY | File::CREAT | File::EXCL | File::NOFOLLOW, 0o600)
                                      rescue Errno::EEXIST
                                        problem!(error, :exists, dst)
                                      end
                                      created = true
                                    end) do |buffer|
          yield buffer if block_given?
          out.write(buffer)
        end
        out.flush
        out.fsync
        File.chmod(mode, dst)
        File.chown(uid, gid, dst) if uid && gid
        done = true
        hex
      ensure
        begin
          out.close unless out.nil? || out.closed?
        rescue StandardError
          nil
        end
        if created && !done
          begin
            File.unlink(dst)
          rescue SystemCallError
            nil
          end
        end
      end
    end

    def copy_item(root, rel, dst_root, dst_rel, private: false, uid: nil, gid: nil, error: nil)
      src = File.join(root, rel)
      dst = File.join(dst_root, dst_rel)
      make_copy_parents(dst_root, dst_rel, private, uid, gid, error)
      copy_node(src, dst, private, uid, gid, error)
      dst
    end

    def make_copy_parents(root, rel, private, uid, gid, error)
      parts = rel.split('/')
      parts[0...-1].each_with_index do |_part, index|
        path = File.join(root, parts[0..index].join('/'))
        st = Files.lstat(path)
        if st
          bad = if private
                  dir_problem(path, st, uids: [Process.euid], mode: 0o700, acl: true)
                elsif st.symlink? || !st.directory?
                  :not_folder
                end
          problem!(error, :parent, path, st) if bad
        else
          mode = private ? 0o700 : 0o755
          Dir.mkdir(path, mode)
          File.chmod(mode, path)
          File.chown(uid, gid, path) if uid && gid
        end
      end
    end

    def copy_node(src, dst, private, uid, gid, error)
      st = Files.lstat(src)
      problem!(error, :missing, src) unless st
      if st.symlink?
        problem!(error, :link, src, st)
      elsif st.directory?
        mode = private ? 0o700 : 0o755
        existing = Files.lstat(dst)
        if existing
          problem!(error, :parent, dst, existing) if existing.symlink? || !existing.directory?
        else
          Dir.mkdir(dst, mode)
          File.chown(uid, gid, dst) if uid && gid
        end
        File.chmod(mode, dst)
        Dir.entries(src).sort.each do |name|
          next if name == '.' || name == '..'
          path = File.join(src, name)
          child = Files.lstat(path)
          bad = name_problem(name)
          problem!(error, bad, path, child) if bad
          copy_node(path, File.join(dst, name), private, uid, gid, error)
        end
      elsif st.file?
        problem!(error, :hardlink, src, st) if st.nlink > 1
        mode = if private
                 (st.mode & 0o111) != 0 ? 0o500 : 0o400
               else
                 (st.mode & 0o111) != 0 ? 0o555 : 0o444
               end
        copy_file(src, dst, mode: mode, uid: uid, gid: gid, error: error)
      else
        problem!(error, :special, src, st)
      end
    end
  end
end
