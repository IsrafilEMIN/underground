module UG
  module Proc
    def self.run(argv, env: {}, chdir: nil, user: nil, timeout: nil, max_output: 65_536, dir: nil, pgroup: true,
                  stdin: nil, separate: false)
      out_path = nil
      err_path = nil
      out_io = nil
      err_io = nil
      loop do
        out_path = File.join(dir || File.dirname(chdir.to_s), ".out.#{::Process.pid}.#{rand(1_000_000)}")
        begin
          out_io = File.open(out_path, File::RDWR | File::CREAT | File::EXCL | File::NOFOLLOW, 0o600)
          out_io.binmode
          break
        rescue Errno::EEXIST
          next
        end
      end
      if separate
        loop do
          err_path = File.join(dir || File.dirname(chdir.to_s), ".err.#{::Process.pid}.#{rand(1_000_000)}")
          begin
            err_io = File.open(err_path, File::RDWR | File::CREAT | File::EXCL | File::NOFOLLOW, 0o600)
            err_io.binmode
            break
          rescue Errno::EEXIST
            next
          end
        end
      end
      root_spawn = !user.nil? && ::Process.euid == 0
      command = if root_spawn
                  ['/usr/bin/sudo', '-n', '-u', user, '--', '/usr/bin/env', '-i'] +
                    env.map { |key, value| "#{key}=#{value}" } +
                    ['/bin/sh', '-c', 'cd "$HOME" || exit 125; exec "$@"', 'sh', *argv]
                else
                  argv
                end
      spawn_env = root_spawn ? {} : env
      in_r = nil
      in_w = nil
      if stdin
        in_r, in_w = IO.pipe
      end
      opts = { in: in_r || File::NULL, out: out_io, err: err_io || [:child, :out],
               unsetenv_others: true, pgroup: pgroup }
      opts[:err] = err_io if err_io
      opts[:chdir] = chdir if chdir
      begin
        pid = ::Process.spawn(spawn_env, *command, opts)
        if stdin
          in_r.close
          in_r = nil
          begin
            in_w.write(stdin)
          rescue SystemCallError, IOError
            nil
          ensure
            begin
              in_w.close
            rescue StandardError
              nil
            end
            in_w = nil
          end
        end
        deadline = timeout ? ::Process.clock_gettime(::Process::CLOCK_MONOTONIC) + timeout : nil
        status = nil
        loop do
          _, st = ::Process.wait2(pid, ::Process::WNOHANG)
          if st
            status = st
            break
          end
          if deadline && ::Process.clock_gettime(::Process::CLOCK_MONOTONIC) > deadline
            begin
              ::Process.kill('KILL', -pid)
            rescue StandardError
              begin
                ::Process.kill('KILL', pid)
              rescue StandardError
                nil
              end
            end
            begin
              ::Process.wait2(pid)
            rescue StandardError
              nil
            end
            return separate ? [124, '', ''] : [124, '']
          end
          sleep 0.05
        end
        rc = status.exitstatus || (128 + status.termsig.to_i)
        out = read_text(out_io, max_output)
        return separate ? [rc, out, read_text(err_io, max_output)] : [rc, out]
      rescue SystemCallError, ArgumentError
        return separate ? [77, '', ''] : [77, '']
      ensure
        [in_r, in_w].each do |io|
          next unless io
          begin
            io.close unless io.closed?
          rescue StandardError
            nil
          end
        end
        [out_io, err_io].each do |io|
          next unless io
          begin
            io.close unless io.closed?
          rescue StandardError
            nil
          end
        end
        [out_path, err_path].each do |path|
          next unless path
          begin
            File.unlink(path) if File.lstat(path)
          rescue SystemCallError
            nil
          end
        end
      end
    end

    def self.read_text(io, limit)
      return '' unless io
      io.rewind
      io.read(limit) || ''
    rescue SystemCallError
      ''
    end
  end
end
