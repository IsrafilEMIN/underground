#!/usr/bin/env ruby
require 'digest'
require 'fileutils'
require 'json'
require 'open3'
require 'securerandom'
load File.join(__dir__, 'dream-apply')

Encoding.default_external = Encoding::UTF_8

module DreamComplaints
  MAX_COMPLAINTS = 15
  BATCH = 5
  MAX_ATTEMPTS = 3
  MAX_OUTPUTS = 30
  MAX_CONTROLS = 6
  MAX_FALSE_ALARMS = 1
  TEXT_CAP = 3000
  REQUEST_CAP = 800
  TARGET_RE = %r{\A(?:AGENTS\.md|RULES\.md|WATCHDOG\.md|skills/[A-Za-z0-9_-]+/SKILL\.md)\z}.freeze

  class Failure < StandardError; end

  module_function

  def cut(text, limit)
    text.length > limit ? "#{text[0, limit]} [cut]" : text
  end

  def one_line(text, limit = 300)
    cut(text.to_s.gsub(/[[:space:]]+/, ' ').strip, limit)
  end

  def json_block(answer)
    body = answer[/^```json\s*\n(.*?)^```\s*$/m, 1] || answer[/\{.*\}/m]
    raise Failure, 'the answer has no JSON object' unless body

    value = JSON.parse(body)
    raise Failure, 'the answer is not a JSON object' unless value.is_a?(Hash)

    value
  rescue JSON::ParserError
    raise Failure, 'the answer has broken JSON'
  end

  def read_session(file)
    File.foreach(file).map do |line|
      event = begin
        JSON.parse(line.scrub)
      rescue JSON::ParserError
        nil
      end
      event if event.is_a?(Hash) && event['type'] == 'message' && event['message'].is_a?(Hash)
    end.compact
  end

  def message_text(message)
    content = message['content']
    return content if content.is_a?(String)

    Array(content).select { |part| part['type'] == 'text' }.map { |part| part['text'] }.join("\n")
  end

  def owner_message?(event)
    event['message']['role'] == 'user' && event['message']['attribution'] != 'agent'
  end

  def outputs(events)
    request = ''
    events.flat_map do |event|
      message = event['message']
      request = message_text(message) if owner_message?(event)
      next [] unless message['role'] == 'assistant'

      items = message['content'].is_a?(Array) ? message['content'].select { |part| part['type'] == 'toolCall' } : []
      items = items.map { |part| ['tool call', "#{part['name']} #{JSON.generate(part['arguments'])}"] }
      text = message_text(message)
      items.unshift(['reply', text]) unless text.strip.empty?
      items.map { |kind, body| { 'kind' => kind, 'request' => cut(request, REQUEST_CAP), 'text' => cut(body, TEXT_CAP) } }
    end
  end

  def evenly(items, count)
    return items if items.length <= count

    Array.new(count) { |i| items[i * items.length / count] }
  end

  def sentences(text)
    text.lines.flat_map { |line| line.strip.sub(/\A[-*] /, '').split(/(?<=[.!?;]) +/) }.reject(&:empty?)
  end

  def removed(old, new)
    sentences(old) - sentences(new)
  end

  def item_text(label, item)
    "#### Output #{label} (#{item['kind']})\nOwner request before it:\n#{item['request']}\n\nOutput:\n#{item['text']}\n"
  end

  class Loop
    include DreamComplaints

    attr_reader :notes

    def initialize(run:, instructions:, sessions:, omp:, model:)
      @run = run
      @instructions = instructions
      @sessions = sessions
      @omp = omp
      @model = model
      @work = File.join(run, 'complaints')
      @config = File.join(run, 'agent', 'inputs', 'config')
      @notes = []
      FileUtils.mkdir_p(@work)
    end

    def call(research)
      @complaints = collect(research)
      @complaints.each_slice(BATCH).with_index(1) do |open, batch|
        @batch = batch
        session = SecureRandom.uuid
        (1..MAX_ATTEMPTS).each do |attempt|
          break if open.empty?

          candidates = keep_instructions(write_rules(open, attempt, session), attempt)
          judge(candidates, attempt) unless candidates.empty?
          open = open.reject { |item| item[:passed] || item[:skip] }
        end
      end
      @complaints
    end

    private

    def collect(research)
      list = json_block(research)['complaints']
      raise Failure, 'the research answer has no complaints list' unless list.is_a?(Array)

      list.drop(MAX_COMPLAINTS).each do |entry|
        @notes << "#{one_line(entry.is_a?(Hash) ? entry['complaint'] : entry)} Reason: the limit is #{MAX_COMPLAINTS} complaints each night"
      end
      list.first(MAX_COMPLAINTS).map.with_index(1) { |entry, id| evidence(entry, id) }.compact
    end

    def evidence(entry, id)
      text = entry.is_a?(Hash) ? one_line(entry['complaint']) : ''
      if text.empty?
        @notes << "complaint #{id} has no text"
        return
      end

      file = @sessions.find { |path| File.basename(path, '.jsonl').split('_').last == entry['session'] }
      events = file ? read_session(file) : []
      at = events.index { |event| owner_message?(event) && event['timestamp'] == entry['at'] }
      if at.nil?
        @notes << "no owner message in the sessions matches this complaint: #{text}"
        return
      end
      before = outputs(events[0...at]).last(MAX_OUTPUTS)
      if before.empty?
        @notes << "no agent output comes before this complaint: #{text}"
        return
      end

      { id: id, complaint: text, words: cut(message_text(events[at]['message']), TEXT_CAP), file: file,
        earlier: one_line(entry['earlier'], 80), outputs: before }
    end

    def write_rules(open, attempt, session)
      rules = json_block(ask("rule-#{attempt}", rule_message(open, attempt), session, '--tools', 'read,grep,glob'))['rules']
      raise Failure, 'the answer has no rules list' unless rules.is_a?(Array)

      ready = @complaints.select { |item| item[:passed] }
      open.each do |item|
        item[:attempt] = attempt
        item[:candidate] = rules.find { |rule| rule.is_a?(Hash) && rule['id'] == item[:id] }
        item[:problem] = check(item, item[:candidate])
        next if item[:problem] || item[:skip]

        item[:problem] = overlap(item, ready)
        ready << item unless item[:problem]
      end
      open.reject { |item| item[:problem] || item[:skip] }
    rescue Failure => e
      open.each { |item| item[:problem] = e.message }
      []
    end

    def overlap(item, ready)
      versions = [*ready, item].select { |other| other[:target] == item[:target] }.map { |other| [other[:id], other[:after]] }
      DreamApply.merge(item[:before], versions)
      nil
    rescue DreamApply::Conflict
      "another rule of this night changes the same sentence of #{item[:target]}; put this rule on a new line and leave that sentence as it is"
    end

    def rule_message(open, attempt)
      parts = open.map do |item|
        part = +"\n## Complaint #{item[:id]}\n#{item[:complaint]}\n"
        part << "Earlier rule: #{item[:earlier]}\n" unless item[:earlier].empty?
        part << "\nThe owner's message:\n#{item[:words]}\n\n### Agent outputs before it, oldest first\n\n"
        part << item[:outputs].map.with_index(1) { |output, n| item_text(n, output) }.join("\n")
        part << "\n### Your last try failed\n#{item[:problem]}\n#{JSON.generate(item[:candidate])}\n" if attempt > 1
        part
      end
      "#{instruction('complaint-rule')}\nConfig copies: #{@config}/.agents/{AGENTS,RULES,WATCHDOG}.md and #{@config}/.omp/agent/skills/<name>/SKILL.md\n#{parts.join}"
    end

    def instruction(name)
      File.read(File.join(@instructions, "#{name}.md"))
    end

    def check(item, candidate)
      return 'the answer has no rule for this complaint' unless candidate

      skip = one_line(candidate['skip'])
      unless skip.empty?
        item[:skip] = skip
        return
      end
      title, target, find, replace = values = candidate.values_at('title', 'target', 'find', 'replace')
      return 'title, target, find and replace must be text' unless values.all? { |v| v.is_a?(String) && !v.strip.empty? }
      return "#{target} is not an allowed target" unless target.match?(TARGET_RE)

      number = candidate['output']
      return 'output must be the number of one listed output' unless number.is_a?(Integer) && number.between?(1, item[:outputs].length)

      path = File.join(@config, target.start_with?('skills/') ? '.omp/agent' : '.agents', target)
      return "#{target} is not in the config copies" unless File.file?(path)

      text = File.read(path)
      find = find.chomp
      replace = replace.chomp
      return "find must be whole lines that occur exactly once in #{target}" unless "\n#{text}\n".scan("\n#{find}\n").length == 1

      added = replace.lines.map(&:chomp) - find.lines.map(&:chomp)
      return 'replace adds no new rule text' if added.all? { |line| line.strip.empty? }

      item.merge!(target: target, title: one_line(title, 100), rule: added.join("\n"), bad: item[:outputs][number - 1],
                  old: find, new: replace, removed: removed(find, replace),
                  before: text, after: "\n#{text}\n".sub("\n#{find}\n") { "\n#{replace}\n" }[1..-2])
      nil
    end

    def keep_instructions(candidates, attempt)
      risky = candidates.reject { |item| item[:removed].empty? }
      return candidates if risky.empty?

      message = instruction('complaint-keep')
      risky.each do |item|
        numbered = item[:removed].map.with_index(1) { |sentence, n| "#{n}. #{sentence}" }.join("\n")
        message << "\n## Change #{item[:id]}\n### Old lines\n#{item[:old]}\n\n### New lines\n#{item[:new]}\n\n### Old sentences to check\n#{numbered}\n"
      end
      lost = json_block(ask("keep-#{attempt}", message, SecureRandom.uuid))['lost']
      raise Failure, 'the answer has no lost list' unless lost.is_a?(Hash)

      risky.each { |item| item[:problem] = loss(item, lost[item[:id].to_s]) }
      candidates.reject { |item| item[:problem] }
    rescue Failure => e
      risky.each { |item| item[:problem] = "the check for lost instructions gave no result: #{e.message}" }
      candidates - risky
    end

    def loss(item, numbers)
      return 'the check for lost instructions gave no result for this rule' unless numbers.is_a?(Array)
      return if numbers.empty?

      texts = item[:removed].select.with_index(1) { |_, n| numbers.include?(n) }
      "the change loses an existing instruction; keep it: #{(texts.empty? ? item[:removed] : texts).join(' ')}"
    end

    def judge(candidates, attempt)
      message = instruction('complaint-check')
      candidates.each do |item|
        item[:controls] = controls(item)
        labelled = [item[:bad], *item[:controls]].sort_by { |output| Digest::SHA256.hexdigest("#{item[:id]}#{output['text']}") }
        item[:label] = labelled.index { |output| output.equal?(item[:bad]) } + 1
        message << "\n## Rule #{item[:id]}\n#{item[:rule]}\n\n"
        message << labelled.map.with_index(1) { |output, n| item_text(n, output) }.join("\n")
      end
      broken = json_block(ask("check-#{attempt}", message, SecureRandom.uuid))['broken']
      raise Failure, 'the answer has no broken list' unless broken.is_a?(Hash)

      candidates.each { |item| verdict(item, broken[item[:id].to_s]) }
    rescue Failure => e
      candidates.each { |item| item[:problem] = "the check gave no result: #{e.message}" }
    end

    def verdict(item, flagged)
      unless flagged.is_a?(Array)
        item[:problem] = 'the check gave no result for this rule'
        return
      end
      item[:false_alarms] = (flagged.uniq - [item[:label]]).length
      if !flagged.include?(item[:label])
        item[:problem] = 'a reader who sees only the rule text says that the bad output does not break it'
      elsif item[:false_alarms] > MAX_FALSE_ALARMS
        item[:problem] = "the rule is too wide: #{item[:false_alarms]} of #{item[:controls].length} other outputs also break it"
      else
        item[:passed] = true
      end
    end

    def controls(item)
      @pool ||= @sessions.map { |file| [file, evenly(outputs(read_session(file)), MAX_OUTPUTS)] }
      others = @pool.reject { |file, _| file == item[:file] }.flat_map(&:last)
      evenly(others.select { |output| output['kind'] == item[:bad]['kind'] }, MAX_CONTROLS)
    end

    def ask(step, message, session, *flags)
      name = "#{@batch}-#{step}"
      File.write(File.join(@work, "#{name}.prompt.md"), message)
      out, err, status = Open3.capture3(
        @omp, '-p', '--no-tools', '--no-title', '--agent-name', 'dream', '--session-dir', @work, '--session-id', session,
        '--model', @model, '--config', File.join(@run, 'agent', 'config.yml'), '--max-time', '10m', *flags, message,
        chdir: File.join(@run, 'agent'), stdin_data: ''
      )
      File.write(File.join(@work, "#{name}.md"), out)
      File.write(File.join(@work, "#{name}.err"), err)
      raise Failure, "omp failed in #{name}; read #{@work}/#{name}.err" unless status.success?

      out.scrub
    end
  end

  def diff(item, dir)
    paths = %w[before after].map { |side| File.join(dir, side) }
    File.write(paths[0], item[:before])
    File.write(paths[1], item[:after])
    out, = Open3.capture2('/usr/bin/diff', '-U1', '-L', "a/#{item[:target]}", '-L', "b/#{item[:target]}", *paths)
    out.lines.map(&:chomp)
  end

  def proposal(item, number, dir)
    again = item[:earlier].empty? ? '' : " It came back after an earlier rule (#{item[:earlier]})."
    [
      "### #{number}. Stop: #{item[:title]}",
      "Target: #{item[:target]}",
      "Evidence: You complained: #{item[:complaint]}#{again}",
      "Test: passed on try #{item[:attempt]}. A separate check found the bad output from the rule text alone and flagged " \
      "#{item[:false_alarms]} of #{item[:controls].length} other outputs. This does not prove that the agent will obey the rule.",
      'Change:', '~~~diff', *diff(item, dir), '~~~', 'Status: pending'
    ]
  end

  def section_end(lines, start)
    fenced = false
    (start + 1...lines.length).each do |i|
      fenced = !fenced if lines[i].start_with?('```', '~~~')
      return i if !fenced && lines[i].start_with?('## ')
    end
    lines.length
  end

  def insert(report, complaints, notes, dir)
    lines = report.lines.map(&:chomp)
    passed, rest = complaints.partition { |item| item[:passed] }
    unless passed.empty?
      start = lines.index('## Proposals')
      if start.nil?
        start = lines.index('## Notes') || lines.length
        lines.insert(start, '## Proposals', '')
      end
      stop = section_end(lines, start)
      section = lines[start + 1...stop].reject { |line| line.strip.match?(/\ANone\.?\z/i) }
      section.pop while section.last && section.last.strip.empty?
      number = section.map { |line| line[/\A### (\d+)\./, 1].to_i }.max || 0
      passed.each.with_index(number + 1) { |item, n| section.push('', *proposal(item, n, dir)) }
      lines[start + 1...stop] = section.push('')
    end
    left = rest.map { |item| "#{item[:complaint]} Reason: #{item[:skip] || item[:problem]}" } + notes
    lines.push('', '## Complaints without a suggestion', *left.map { |note| "- #{one_line(note, 600)}" }) unless left.empty?
    "#{lines.join("\n")}\n"
  end

  def show_removed(report)
    lines = report.lines.map(&:chomp)
    start = lines.index('## Proposals')
    return report unless start

    out = lines[0..start]
    stop = section_end(lines, start)
    lines[start + 1...stop].slice_before(/\A### \d+\. /).each do |part|
      open = part.index { |line| line.match?(/\A(?:```|~~~)diff/) }
      if open
        body = part[open + 1..-1].take_while { |line| !line.match?(/\A(?:```|~~~)\z/) }
        body = body.drop_while { |line| !line.start_with?('@@') }
        old = body.select { |line| line.start_with?('-') }.map { |line| line[1..-1] }
        new = body.select { |line| line.start_with?('+', ' ') }.map { |line| line[1..-1] }
        gone = removed(old.join("\n"), new.join("\n"))
        part.insert(part.index('Change:') || open, *gone.map { |text| "Removes or changes: \"#{text}\"" })
      end
      out.concat(part)
    end
    "#{out.concat(lines[stop..-1]).join("\n")}\n"
  end

  def main(argv)
    command, run, *rest = argv
    return print(show_removed(File.read(run))) if command == 'removed'

    state = File.join(run, 'complaints.state')
    if command == 'loop'
      instructions, omp, model, *sessions = rest
      runner = Loop.new(run: run, instructions: instructions, sessions: sessions, omp: omp, model: model)
      complaints = runner.call(File.read(File.join(run, 'omp-research.md')).scrub)
      File.binwrite(state, Marshal.dump([complaints, runner.notes]))
      complaints.each { |item| puts "- #{item[:title]} (#{item[:target]})" if item[:passed] }
    else
      complaints, notes = Marshal.load(File.binread(state))
      print insert(File.read(rest.fetch(0)), complaints, notes, File.join(run, 'complaints'))
    end
  rescue Failure => e
    warn e.message
    exit 1
  end
end

DreamComplaints.main(ARGV) if $PROGRAM_NAME == __FILE__
