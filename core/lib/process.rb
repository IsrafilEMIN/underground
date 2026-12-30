require 'timeout'
require 'io/wait'
require_relative 'files'

module UG
  module ChildProcess
    module_function

    def path_in_use?(target)
      return false unless target.is_a?(String) && target.start_with?('/') && target != '/'
      st = Files.lstat(target)
      return false unless st
      return proc_reader?(target, st.directory?) if File.directory?('/proc')
      lsof = %w[/usr/sbin/lsof /usr/bin/lsof].find do |path|
        meta = Files.lstat(path)
        meta&.file? && (meta.mode & 0o022).zero? && File.executable?(path)
      end
      return true unless lsof
      args = [lsof, '-nP', '-F', 'p']
      args << '+D' if st.directory?
      status, out = run(args << target, env: {}, timeout: 5, max_output: 65_536, stderr: 0)
      return true unless [0, 1].include?(status.exitstatus)
      out.each_line.any? { |line| line.start_with?('p') }
    rescue Timeout::Error, SystemCallError
      true
    end

    def proc_reader?(target, directory)
      prefix = "#{target}/" if directory
      matches = lambda do |path|
        clean = path.sub(/ \(deleted\)\z/, '')
        clean == target || (prefix && clean.start_with?(prefix))
      end
      Dir.glob('/proc/[0-9]*').each do |folder|
        next if File.basename(folder).to_i == Process.pid
        Dir.glob("#{folder}/{cwd,exe,fd/*}").each do |link|
          return true if matches.call(File.readlink(link))
        rescue SystemCallError
          next
        end
        File.foreach(File.join(folder, 'maps')) do |line|
          path = line.chomp.split(/\s+/, 6)[5]
          return true if path && matches.call(path)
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
        remaining = deadline - monotonic
        return nil unless remaining.positive?
        sleep [remaining, 0.01].min
      end
    end

    def signal_group(pid, signal)
      Process.kill(signal, -pid)
    rescue Errno::ESRCH
      nil
    end

    def stop(pid, grace: 0, status: nil)
      if !status && grace.positive?
        signal_group(pid, 'TERM')
        status = wait_until(pid, monotonic + grace)
      end
      signal_group(pid, 'KILL')
      status || Process.waitpid2(pid).last
    rescue Errno::ECHILD
      status
    end

    def drain(streams, io)
      data = io.read_nonblock(65_536, exception: false)
      return streams.delete(io) if data.nil?
      return if data == :wait_readable
      buffer, limit = streams.fetch(io)
      room = limit - buffer.bytesize
      buffer << (room >= data.bytesize ? data : data.byteslice(0, room)) if room.positive?
    end

    def run(argv, env:, timeout:, max_output:, stderr: nil, stdin: nil, chdir: nil, user: nil, file_limit: nil, grace: nil)
      if user && Process.euid.zero?
        argv = ['/usr/bin/sudo', '-n', '-u', user, '--', '/usr/bin/env', '-i',
                *env.map { |key, value| "#{key}=#{value}" }, '/bin/sh', '-c',
                'cd "$HOME" || exit 125; exec "$@"', 'sh', *argv]
        env = {}
      end
      deadline = monotonic + timeout if timeout
      out, err = ''.b, ''.b
      streams = {}
      opts = { unsetenv_others: true, pgroup: true }
      opts[:rlimit_fsize] = file_limit if file_limit
      if max_output
        reader, writer = IO.pipe
        streams[reader] = [out, max_output]
        opts[:out] = writer
        if stderr && stderr.positive?
          errors, err_writer = IO.pipe
          streams[errors] = [err, stderr]
        end
        opts[:err] = err_writer || (stderr ? File::NULL : [:child, :out])
      end
      opts[:chdir] = chdir if chdir
      status = nil
      stopped = false
      input, sender = IO.pipe if stdin.is_a?(String)
      opts[:in] = input || File::NULL unless stdin == :inherit
      program = argv.first
      program = [program, program] if program.is_a?(String)
      pid = Process.spawn(env, program, *argv.drop(1), opts)
      [writer, err_writer, input].compact.each(&:close)
      yield pid if block_given?
      sent = 0
      timed_out = false
      loop do
        status = if streams.empty? && !sender
                   wait_until(pid, deadline)
                 else
                   Process.waitpid2(pid, Process::WNOHANG)&.last
                 end
        if status
          signal_group(pid, 'KILL') if grace
          stopped = true
          break
        end
        remaining = deadline && deadline - monotonic
        if remaining && remaining <= 0
          raise Timeout::Error unless grace
          timed_out = true
          status = stop(pid, grace: grace)
          stopped = true
          break
        end
        wait = remaining && remaining < 0.02 ? remaining : 0.02
        ready = IO.select(streams.keys, sender ? [sender] : nil, nil, wait)
        next unless ready
        ready[0].each { |io| drain(streams, io) }
        next if ready[1].empty?
        begin
          n = sender.write_nonblock(stdin.byteslice(sent, 65_536), exception: false)
          sent += n if n.is_a?(Integer)
          next if sent < stdin.bytesize
        rescue Errno::EPIPE
        end
        sender.close
        sender = nil
      end
      # Only drain bytes already buffered at exit. Descendants may hold a pipe open.
      streams.each do |io, (buffer, limit)|
        available = io.nread
        next if available.zero?
        room = limit - buffer.bytesize
        buffer << io.read([available, room].min).to_s if room.positive?
      end
      [status, out, err, timed_out]
    ensure
      [reader, writer, errors, err_writer, input, sender].compact.each { |io| io.close unless io.closed? }
      stop(pid, status: status) if pid && !stopped
    end
  end
end
