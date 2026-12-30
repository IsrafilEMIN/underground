require 'digest'
require 'json'
require_relative 'files'

module UG
  module Paths
    MAX_PATH = 4096
    MAX_NAME = 255
    CONTROL = /[\p{Cc}\p{Cf}]/.freeze
    ROOT_RE = /\A\/[A-Za-z0-9._-]+(?:\/[A-Za-z0-9._-]+)*\z/.freeze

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
      return false unless value.is_a?(String) && !value.empty? && value.valid_encoding?
      return false if value.bytesize > MAX_PATH || value.strip.empty?
      return false if CONTROL.match?(value)
      return false if value.start_with?('/', ' ') || value.end_with?('/', ' ')
      value.split('/', -1).all? { |part| plain_part?(part) }
    rescue ArgumentError
      false
    end

    def plain_part?(part)
      !part.empty? && part != '.' && part != '..' && part.bytesize <= MAX_NAME && !Files.reserved?(part)
    end

    def snapshot_relative?(value)
      return false unless value.is_a?(String) && !value.empty?
      return false if value.start_with?('/') || value.include?("\0")
      value.split('/', -1).none? { |part| part.empty? || part == '.' || part == '..' }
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

    def check_chain!(path, uids:, acl: true, sticky: true, error: nil)
      bad = chain_problem(path, uids: uids, acl: acl, sticky: sticky)
      problem!(error, bad[0], bad[1], bad[2]) if bad
      true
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

    def walk(root, names: false, error: nil, &block)
      walk_dir(root, '', names, error, &block)
    end

    def walk_dir(dir, prefix, names, error, &block)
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
        elsif st.directory?
          yield rel, path, st
          walk_dir(path, rel, names, error, &block)
        elsif st.file?
          yield rel, path, st
        else
          problem!(error, :special, path, st)
        end
      end
    end

    def verify_private_tree!(root, error: nil)
      st = Files.lstat(root)
      bad = dir_problem(root, st, uids: [Process.euid], mode: 0o700, acl: true)
      problem!(error, bad, root, st) if bad
      verify_private_dir!(root, error)
      true
    end

    def verify_private_dir!(dir, error)
      Dir.entries(dir).sort.each do |name|
        next if name == '.' || name == '..'
        path = File.join(dir, name)
        st = Files.lstat(path)
        problem!(error, :missing, path) unless st
        bad = name_problem(name)
        problem!(error, bad, path, st) if bad
        if st.symlink?
          problem!(error, :link, path, st)
        elsif st.directory?
          inner = dir_problem(path, st, uids: [Process.euid], mode: 0o700, acl: true)
          problem!(error, inner, path, st) if inner
          verify_private_dir!(path, error)
        elsif st.file?
          problem!(error, :owner, path, st) unless st.uid == Process.euid
          problem!(error, :hardlink, path, st) if st.nlink != 1
          unless (st.mode & 0o7000) == 0 && [0o400, 0o500].include?(st.mode & 0o777)
            problem!(error, :mode, path, st)
          end
          problem!(error, :acl, path, st) if Files.acl_allows?(path)
        else
          problem!(error, :special, path, st)
        end
      end
    end

    def digest(root, error: nil)
      sha = Digest::SHA256.new
      feed_digest(sha, root, '', error)
      sha.hexdigest
    end

    def feed_digest(sha, dir, rel, error)
      Dir.entries(dir).sort.each do |name|
        next if name == '.' || name == '..'
        child = rel.empty? ? name : "#{rel}/#{name}"
        path = File.join(dir, name)
        st = File.lstat(path)
        if st.symlink?
          problem!(error, :link, path, st)
        elsif st.directory?
          sha.update("d #{child.bytesize}:#{child} #{st.mode & 0o777}\n")
          feed_digest(sha, path, child, error)
        elsif st.file?
          file_sha = Digest::SHA256.new
          File.open(path, 'rb') do |file|
            buffer = ''
            file_sha.update(buffer) while file.read(65_536, buffer)
          end
          sha.update("f #{child.bytesize}:#{child} #{st.mode & 0o777} #{st.size} #{file_sha.hexdigest}\n")
        else
          problem!(error, :special, path, st)
        end
      end
    end

    def same_item?(one, two, from_source: false)
      sa = Files.lstat(one)
      sb = Files.lstat(two)
      return false unless sa && sb
      if sa.directory?
        return false unless sb.directory?
        expected = from_source ? 0o755 : (sa.mode & 0o777)
        return false unless (sb.mode & 0o777) == expected
        ea = Dir.entries(one).sort.reject { |n| n == '.' || n == '..' }
        eb = Dir.entries(two).sort.reject { |n| n == '.' || n == '..' }
        return false unless ea == eb
        ea.all? { |n| same_item?(File.join(one, n), File.join(two, n), from_source: from_source) }
      elsif sa.file?
        return false unless sb.file?
        expected = if from_source
                     (sa.mode & 0o111) != 0 ? 0o555 : 0o444
                   else
                     sa.mode & 0o777
                   end
        return false unless (sb.mode & 0o777) == expected
        File.open(one, 'rb') { |f| f.read } == File.open(two, 'rb') { |f| f.read }
      else
        false
      end
    rescue SystemCallError
      false
    end

    def tree_equal?(one, two, from_source: false)
      same_item?(one, two, from_source: from_source)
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

    def copy_file(src, dst, mode:, uid: nil, gid: nil, expected_sha: nil, expected_size: nil,
                  max_bytes: nil, src_uid: nil, src_gid: nil, src_mode: nil, error: nil)
      before = Files.lstat(src)
      problem!(error, :missing, src) unless before
      problem!(error, :not_file, src, before) if before.symlink? || !before.file?
      problem!(error, :owner, src, before) if src_uid && before.uid != src_uid
      problem!(error, :owner, src, before) if src_gid && before.gid != src_gid
      problem!(error, :mode, src, before) if src_mode && (before.mode & 0o777) != src_mode
      sha = Digest::SHA256.new
      size = 0
      created = false
      done = false
      begin
        File.open(src, File::RDONLY | File::NOFOLLOW) do |inp|
          st = inp.stat
          problem!(error, :changed, src, before) unless st.file? && st.dev == before.dev && st.ino == before.ino
          out = begin
            File.open(dst, File::WRONLY | File::CREAT | File::EXCL | File::NOFOLLOW, 0o600)
          rescue Errno::EEXIST
            problem!(error, :exists, dst)
          end
          created = true
          begin
            buffer = ''
            while inp.read(65_536, buffer)
              size += buffer.bytesize
              problem!(error, :large, src, before) if max_bytes && size > max_bytes
              sha.update(buffer)
              out.write(buffer)
            end
            out.flush
            out.fsync
          ensure
            out.close
          end
        end
        hex = sha.hexdigest
        after = Files.lstat(src)
        unchanged = after && after.dev == before.dev && after.ino == before.ino &&
                    after.size == before.size && before.size == size
        problem!(error, :changed, src, before) unless unchanged
        problem!(error, :size, src, before) if expected_size && size != expected_size
        problem!(error, :sha, src, before) if expected_sha && hex != expected_sha
        File.chmod(mode, dst)
        File.chown(uid, gid, dst) if uid && gid
        done = true
        hex
      ensure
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

    def copy_tree(src, dst, private: false, uid: nil, gid: nil, error: nil)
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
