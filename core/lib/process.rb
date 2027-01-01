require 'timeout'
require 'io/wait'
require_relative 'files'

module UG
  module ChildProcess
    module_function

    def path_in_use?(target)
      return false unless target.is_a?(String) && target.start_with?('/') && target != '/'
      return false unless (st = Files.lstat(target))
      return proc_reader?(target, st.directory?) if File.directory?('/proc')
      lsof = %w[/usr/sbin/lsof /usr/bin/lsof].find { |bin| (meta = Files.lstat(bin))&.file? &&
        (meta.mode & 0o022).zero? && File.executable?(bin) }
      return true unless lsof
      args = [lsof, '-nP', '-F', 'p', *(st.directory? ? ['+D'] : []), target]
      status, out = run(args, env: {}, timeout: 5, max_output: 65_536, stderr: 0)
      return true unless [0, 1].include?(status.exitstatus)
      out.each_line.any? { |line| line.start_with?('p') }
    rescue Timeout::Error, SystemCallError
      true
    end

    def proc_reader?(target, directory)
      matches = ->(path) { (rel = path.chomp(' (deleted)')) == target || (directory && rel.start_with?(target + '/')) }
      Dir.glob('/proc/[0-9]*').each do |folder|
        next if File.basename(folder).to_i == Process.pid
        Dir.glob("#{folder}/{cwd,exe,fd/*}").each do |link|
          return true if matches.call(File.readlink(link))
        rescue SystemCallError
          next
        end
        File.foreach(File.join(folder, 'maps')) do |line|
          return true if (path = line.chomp.split(/\s+/, 6)[5]) && matches.call(path)
        end
      rescue SystemCallError
        next
      end
      false
    end

    def monotonic
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def wait_until(pid, deadline)
      return Process.waitpid2(pid).last unless deadline
      loop do
        status = Process.waitpid2(pid, Process::WNOHANG)&.last
        return status if status
        return nil unless (remaining = deadline - monotonic).positive?
        sleep [remaining, 0.01].min
      end
    end

    def signal_group(pid, signal)
      Process.kill(signal, -pid)
    rescue Errno::ESRCH
      nil
    rescue Errno::EPERM
      # macOS refuses a group signal once every member has exited unreaped; signal the leader itself then.
      begin
        Process.kill(signal, pid)
      rescue Errno::ESRCH
        nil
      end
    end

    def stop(pid, grace: 0, status: nil)
      signal_group(pid, 'TERM') if !status && grace.positive?
      status = wait_until(pid, monotonic + grace) if !status && grace.positive?
      signal_group(pid, 'KILL')
      status || Process.waitpid2(pid).last
    rescue Errno::ECHILD
      status
    end

    def run(argv, env:, timeout:, max_output:, stderr: nil, stdin: nil, chdir: nil, user: nil, file_limit: nil, grace: nil)
      if user && Process.euid.zero?
        argv = ['/usr/bin/sudo', '-n', '-u', user, '--', '/usr/bin/env', '-i', *env.map { |k, v| "#{k}=#{v}" },
                '/bin/sh', '-c', 'cd "$HOME" || exit 125; exec "$@"', 'sh', *argv]
        env = {}
      end
      deadline = monotonic + timeout if timeout
      out, err, streams = ''.b, ''.b, {}
      opts = { unsetenv_others: true, pgroup: true, rlimit_fsize: file_limit }.compact
      if max_output
        reader, writer = IO.pipe
        streams[reader] = [out, max_output]
        errors, err_writer = IO.pipe if stderr && stderr.positive?
        streams[errors] = [err, stderr] if errors
        opts.merge!(out: writer, err: err_writer || (stderr ? File::NULL : [:child, :out]))
      end
      opts[:chdir] = chdir if chdir
      input, sender = IO.pipe if stdin.is_a?(String)
      opts[:in] = input || File::NULL unless stdin == :inherit
      program = argv.first.is_a?(String) ? [argv.first, argv.first] : argv.first
      pid = Process.spawn(env, program, *argv.drop(1), opts)
      [writer, err_writer, input].compact.each(&:close)
      yield pid if block_given?
      status, sent, timed_out = nil, 0, false
      loop do
        status = Process.waitpid2(pid, Process::WNOHANG)&.last
        signal_group(pid, 'KILL') if status && grace
        break if status
        if (remaining = deadline && deadline - monotonic)&.<= 0
          raise Timeout::Error unless grace
          timed_out, status = true, stop(pid, grace: grace)
          break
        end
        wait = remaining && remaining < 0.02 ? remaining : 0.02
        next unless (ready = IO.select(streams.keys, sender ? [sender] : nil, nil, wait))
        ready[0].each do |io|
          next streams.delete(io) if (data = io.read_nonblock(65_536, exception: false)).nil?
          next unless data.is_a?(String)
          buffer, limit = streams.fetch(io)
          room = limit - buffer.bytesize
          buffer << (room >= data.bytesize ? data : data.byteslice(0, room)) if room.positive?
        end
        next if ready[1].empty?
        begin
          n = sender.write_nonblock(stdin.byteslice(sent, 65_536), exception: false)
          sent += n if n.is_a?(Integer)
          next if sent < stdin.bytesize
        rescue Errno::EPIPE
        end
        sender = sender.close
      end
      streams.each do |io, (buffer, limit)|
        room = [io.nread, limit - buffer.bytesize].min
        buffer << io.read(room).to_s if room.positive?
      end
      [status, out, err, timed_out]
    ensure
      [reader, writer, errors, err_writer, input, sender].compact.each { |io| io.close unless io.closed? }
      stop(pid, status: status) if pid && !status
    end
  end
end
