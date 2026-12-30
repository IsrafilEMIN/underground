require 'timeout'

module UG
  module ChildProcess
    module_function

    def run(argv, env:, timeout:, max_output:, stderr: nil, stdin: nil, chdir: nil, user: nil, file_limit: nil)
      if user && Process.euid.zero?
        argv = ['/usr/bin/sudo', '-n', '-u', user, '--', '/usr/bin/env', '-i',
                *env.map { |key, value| "#{key}=#{value}" }, '/bin/sh', '-c',
                'cd "$HOME" || exit 125; exec "$@"', 'sh', *argv]
        env = {}
      end
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout if timeout
      out, err = ''.b, ''.b
      reader, writer = IO.pipe
      streams = { reader => [out, max_output] }
      if stderr && stderr.positive?
        errors, err_writer = IO.pipe
        streams[errors] = [err, stderr]
      end
      input, sender = IO.pipe if stdin
      opts = { in: input || File::NULL, out: writer, err: err_writer || (stderr ? File::NULL : [:child, :out]),
               unsetenv_others: true, pgroup: true }
      opts[:chdir] = chdir if chdir
      opts[:rlimit_fsize] = file_limit if file_limit
      program = argv.first
      program = [program, program] if program.is_a?(String)
      pid = Process.spawn(env, program, *argv.drop(1), opts)
      [writer, err_writer, input].compact.each(&:close)
      status = nil
      sent = 0
      loop do
        status ||= Process.waitpid2(pid, Process::WNOHANG)&.last
        return [status, out, err] if status && streams.empty?
        remaining = deadline && deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
        raise Timeout::Error if remaining && remaining <= 0
        wait = remaining && remaining < 0.02 ? remaining : 0.02
        ready = IO.select(streams.keys, sender ? [sender] : nil, nil, wait)
        next unless ready
        ready[0].each do |io|
          data = io.read_nonblock(65_536, exception: false)
          if data.nil?
            streams.delete(io)
          elsif data != :wait_readable
            buffer, limit = streams.fetch(io)
            room = limit - buffer.bytesize
            buffer << (room >= data.bytesize ? data : data.byteslice(0, room)) if room.positive?
          end
        end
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
    ensure
      [reader, writer, errors, err_writer, input, sender].compact.each { |io| io.close unless io.closed? }
      if pid && (!status || !streams.empty?)
        begin
          Process.kill('KILL', -pid)
        rescue Errno::ESRCH
        end
        Process.waitpid(pid) unless status
      end
    end
  end
end
