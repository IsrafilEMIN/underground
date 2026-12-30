require 'json'
require 'ipaddr'

module UG
  LOOPBACK = IPAddr.new(Socket::INADDR_LOOPBACK, Socket::AF_INET).to_s.freeze
  COMMIT_RE = /\A(?:[0-9a-f]{40}(?:[0-9a-f]{24})?|local-[0-9a-f]{64})\z/.freeze

  class Error < StandardError
    attr_reader :code, :id, :action

    def initialize(code, id, text, action = nil)
      @code, @id, @action = code, id, action
      super(text)
    end
  end

  module Files
    class Unsafe < StandardError; end

    class StrictHash < Hash
      def []=(key, value)
        raise JSON::ParserError, "duplicate field #{key}" if key?(key)
        super
      end
    end

    DARWIN = RbConfig::CONFIG['host_os'].to_s.include?('darwin')
    READ = File::RDONLY | File::NOFOLLOW | File::NONBLOCK

    module_function

    def lstat(path, *missing)
      File.lstat(path)
    rescue Errno::ENOENT, Errno::ENOTDIR, *missing
      nil
    end

    def trusted_owner?(st)
      st.uid.zero? || st.uid == Process.euid
    end

    def protected_entry?(st)
      trusted_owner?(st) && (st.mode & 0o022).zero?
    end

    def exist?(path)
      !lstat(path).nil?
    end

    def same?(one, two)
      one.dev == two.dev && one.ino == two.ino
    end

    def unchanged?(before, after)
      before && after && same?(before, after) && before.uid == after.uid &&
        before.gid == after.gid && before.mode == after.mode && before.size == after.size &&
        before.ctime == after.ctime && before.mtime == after.mtime
    end

    def remove_tree(path, cleanup: false, reclaim: false)
      st = File.lstat(path)
      return File.unlink(path) unless st.directory?
      begin
        File.chown(0, 0, path) if reclaim && Process.euid.zero?
        File.chmod(0o700, path) unless reclaim && !Process.euid.zero?
      rescue SystemCallError
        raise unless cleanup
      end
      Dir.children(path).sort.each do |name|
        remove_tree(File.join(path, name), cleanup: cleanup, reclaim: reclaim)
      end
      Dir.rmdir(path)
    rescue SystemCallError
      raise unless cleanup
    end

    def fold(name)
      text = name.dup.force_encoding(Encoding::UTF_8)
      text.valid_encoding? ? text.downcase.unicode_normalize(:nfc) : name.b.downcase
    end

    def key_conflict?(values, fold: true, nested: true, unique: true)
      seen = {}
      values.each do |value|
        key = fold ? Files.fold(value.to_s) : value
        return true if unique && seen.key?(key)
        seen[key] = true
      end
      return false unless nested
      seen.each_key do |key|
        offset = 0
        while (slash = key.index('/', offset))
          return true if seen.key?(key[0...slash])
          offset = slash + 1
        end
      end
      false
    end

    def reserved?(name)
      folded = fold(name).b
      folded == '.git'.b || folded.start_with?('.ug-'.b)
    end

    def acl_allows?(path)
      return false unless DARWIN
      out = IO.popen([{ 'LC_ALL' => 'C' }, '/bin/ls', '-lde', path], err: File::NULL, &:read)
      return true unless $?.success? && !out.to_s.empty?
      out.lines.drop(1).any? { |line| line.b.match?(/\A\s*\d+:.*\ballow\b/n) }
    rescue SystemCallError
      true
    end

    def read(path, max, uid: nil, offset: 0, before: nil)
      before ||= lstat(path)
      return nil unless before&.file? && before.size.between?(offset, offset + max) && (uid.nil? || before.uid == uid)
      File.open(path, READ) do |file|
        return nil unless same?(before, file.stat)
        file.seek(offset) unless offset.zero?
        return yield(file) if block_given?
        data = file.read(max + 1) || ''
        data.bytesize > max ? nil : data
      end
    rescue SystemCallError
      nil
    end

    def strict_json(text, max_nesting: 100)
      JSON.parse(text, object_class: StrictHash, max_nesting: max_nesting)
      JSON.parse(text, max_nesting: max_nesting)
    end

    def known_hosts(path = '/etc/ssh/ssh_host_ed25519_key.pub')
      st = lstat(path)
      return unless st&.file?
      read(path, st.size, before: st) do |file|
        key = nil
        file.binmode.each_line do |line|
          line.chomp!
          next if line.empty?
          return if key || line.match?(/[[:cntrl:]]/) || !line.match?(%r{\Assh-ed25519 +[A-Za-z0-9+/=]+( .*)?\z})
          key = line
        end
        "#{LOOPBACK} #{key}\n" if key && unchanged?(st, lstat(path))
      end
    end

    def install_manifest(raw)
      entries = {}
      raw.each_line do |line|
        path, mode, flag = line.split
        expected = case path
                   when %r{\Abin/[a-z0-9][a-z0-9-]*\z} then '555'
                   when %r{\Alib/[A-Za-z0-9][A-Za-z0-9._-]*\z} then '444'
                   else return nil
                   end
        generated = path == 'lib/known_hosts' ? 'generated' : nil
        return nil if entries.key?(path) || mode != expected || flag != generated
        return nil unless line.chomp == [path, mode, generated].compact.join(' ')
        entries[path] = mode.to_i(8)
      end
      return nil unless entries.key?('lib/install-manifest') && entries.key?('lib/known_hosts')
      return nil unless entries.key?('bin/ug-tools') && entries.key?('bin/ug-recover')
      entries
    end

    def read_json(path, max = 1_048_576, uid: nil)
      raw = read(path, max, uid: uid)
      raw && JSON.parse(raw)
    rescue JSON::ParserError, EncodingError
      nil
    end

    def write(path, bytes, mode, uid: nil, gid: nil)
      tmp = nil
      file = nil
      begin
        tmp = File.join(File.dirname(path), ".ug-#{File.basename(path).byteslice(0, 64)}.tmp.#{Process.pid}.#{rand(1_000_000)}")
        file = File.open(tmp, File::WRONLY | File::CREAT | File::EXCL | File::NOFOLLOW, 0o600)
      rescue Errno::EEXIST
        retry
      end
      begin
        file.binmode
        file.write(bytes)
        file.chown(uid, gid) if uid || gid
        file.chmod(mode)
        file.flush
        file.fsync
        file.close
        File.rename(tmp, path)
        tmp = nil
      ensure
        file.close unless file.closed?
        File.unlink(tmp) if tmp && lstat(tmp)
      end
    end

    def publish_link(path, target, tmp)
      File.symlink(target, tmp)
      begin
        yield tmp if block_given?
        File.rename(tmp, path)
        tmp = nil
      ensure
        begin
          File.unlink(tmp) if tmp && lstat(tmp)&.symlink? && File.readlink(tmp) == target
        rescue SystemCallError
          # Preserve the original publication error.
        end
      end
    end

    def lock(path, uid: Process.euid, repair: false, probe: nil)
      before = probe || lstat(path)
      raise Unsafe, 'must be a plain file' if before && !before.file?
      file = probe ? File.open(path, READ) : File.open(path, File::RDWR | File::CREAT | File::NOFOLLOW | File::NONBLOCK, 0o600)
      held = false
      begin
        st = file.stat
        raise Unsafe, 'must be a plain file' unless st.file? && (!before || same?(before, st))
        raise Unsafe, 'belongs to another user' unless st.uid == uid
        if repair
          file.chmod(0o600) unless (st.mode & 0o7777) == 0o600
        elsif (st.mode & 0o022) != 0
          raise Unsafe, 'is open to group or others'
        end
        held = file.flock(File::LOCK_EX | File::LOCK_NB) == 0
        held ? file : nil
      ensure
        file.close unless held
      end
    rescue Errno::ELOOP
      raise Unsafe, 'must be a plain file'
    end

    def with_lock(path, uid: Process.euid, repair: false, busy: nil)
      file = lock(path, uid: uid, repair: repair)
      return busy&.call unless file
      yield file
    ensure
      unlock(file)
    end

    def unlock(file)
      file&.close
    rescue IOError, SystemCallError
      nil
    end

    def available_bytes(path)
      out = IO.popen(['/bin/df', '-kP', path], err: File::NULL, &:read)
      return nil unless $?.success?
      field = out.lines[1].to_s.split[3]
      field&.match?(/\A\d+\z/) ? field.to_i * 1024 : nil
    rescue SystemCallError
      nil
    end
  end
end
