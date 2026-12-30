#!/usr/bin/ruby
require 'etc'
require 'json'
require 'open3'

module BootRegistration
  module_function

  def inspect_job(label, user, argv, plist, loaded, overrides)
    program = argv.first
    unless plist['Label'] == label && plist['UserName'] == user &&
           plist.fetch('Program', program) == program &&
           plist.fetch('ProgramArguments', [plist['Program']]) == argv
      return [77, 'boot identity mismatch', 'check the job label, account and executable']
    end
    unless plist['RunAtLoad'] == true || plist['KeepAlive'] == true
      return [76, 'boot trigger missing', 'check the required startup policy']
    end
    if plist.key?('LimitLoadToSessionType')
      limit = plist['LimitLoadToSessionType']
      unless limit == 'System' || limit == ['System']
        return [76, 'boot item is login-only', 'run the job in the system domain before login']
      end
    end
    override = overrides.lines.find { |line| line.strip.start_with?(%Q{"#{label}"}) }
    enabled = override && override.match?(/=>\s*(?:enabled|false)\s*;?\s*$/)
    if !enabled && (override || plist['Disabled'] == true)
      return [76, 'boot item disabled or unknown', 'check the system domain enablement policy']
    end
    fields = {}
    loaded.each_line do |line|
      match = /^\s*(path|program|username) = (.+)$/.match(line)
      fields[match[1]] ||= match[2] if match
    end
    block = loaded[/^\s*arguments = \{\n(.*?)^\s*\}$/m, 1]
    loaded_args = block ? block.lines.map(&:strip) : [fields['program']]
    unless fields['path'] == "/Library/LaunchDaemons/#{label}.plist" &&
           fields['program'] == program && fields['username'] == user && loaded_args == argv
      return [76, 'loaded system job does not match', 'compare the loaded job with the expected boot item']
    end
    [0, nil, nil]
  end

  def protected_path?(path)
    [path, '/Library/LaunchDaemons', '/Library'].all? do |part|
      st = File.lstat(part)
      next false unless (part == path ? st.file? && st.nlink == 1 : st.directory?)
      next false unless st.uid.zero? && (st.mode & 0o022).zero?
      acl, _, result = Open3.capture3('/bin/ls', '-lde', part)
      result.success? && !acl.empty? && !acl.include?(' allow ')
    end
  end

  def check(label, user, argv)
    return [76, 'macOS required', 'check on the target Mac'] unless RUBY_PLATFORM.include?('darwin')
    account = Etc.getpwnam(user)
    return [77, 'privileged account refused', 'use the service account'] if account.uid.zero?
    path = "/Library/LaunchDaemons/#{label}.plist"
    unless protected_path?(path)
      return [77, 'unsafe boot item', 'check the registered file and permissions']
    end
    json, _, parsed = Open3.capture3('/usr/bin/plutil', '-convert', 'json', '-o', '-', path)
    return [76, 'unreadable boot item', 'check the boot definition'] unless parsed.success?
    loaded, _, present = Open3.capture3('/bin/launchctl', 'print', "system/#{label}")
    return [76, 'system job not loaded', 'check the system registration before reboot'] unless present.success?
    overrides, _, readable = Open3.capture3('/bin/launchctl', 'print-disabled', 'system')
    return [76, 'cannot verify boot policy', 'obtain system job visibility'] unless readable.success?
    plist = JSON.parse(json)
    return [76, 'invalid boot item', 'check the boot definition'] unless plist.is_a?(Hash)
    inspect_job(label, user, argv, plist, loaded, overrides)
  rescue Errno::ENOENT
    [76, 'boot item missing', 'check the system boot item and repeat before login']
  rescue SystemCallError, JSON::ParserError, ArgumentError
    [76, 'boot item cannot be verified', 'check the account and the system boot definition']
  end
end

if $PROGRAM_NAME == __FILE__
  label, user, *argv = ARGV
  unless !argv.empty? && label.match?(/\A[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,126}\z/) &&
         user.match?(/\A[a-zA-Z_][a-zA-Z0-9_-]*\z/) && argv.first.start_with?('/') &&
         argv.none? { |arg| arg.match?(/[\r\n]/) }
    warn 'usage: ruby boot-registration.rb LABEL SERVICE_USER ABSOLUTE_EXECUTABLE [ARG ...]'
    exit 64
  end
  code, error, action = BootRegistration.check(label, user, argv)
  puts JSON.generate(check: 'boot-registration', label: label, exit: code, error: error, action: action)
  exit code
end
