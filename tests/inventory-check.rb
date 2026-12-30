#!/usr/bin/env ruby

require "digest"
require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "socket"
require "tmpdir"

ROOT = File.expand_path("..", __dir__)
TOOL = File.join(ROOT, "migrate", "ug-migrate")
EVIDENCE_TOOL = File.join(ROOT, "tests", "evidence", "ug-evidence")
RETIRE_TOOL = File.join(ROOT, "migrate", "ug-retire-check")
NOW = Time.now.to_i
DAY = 86_400
HOLD = 30 * DAY
BACKUP_SHA = "b" * 64

RUN_ALL = ARGV.empty?

def wanted?(name)
  RUN_ALL || ARGV.delete(name)
end

def check!(condition, message)
  abort message unless condition
end

def run_tool(*args)
  Open3.capture3(RbConfig.ruby, TOOL, "account", *args)
end

def run_evidence(*args)
  Open3.capture3(RbConfig.ruby, EVIDENCE_TOOL, *args)
end

def run_evidence_stdin(args, stdin_data)
  Open3.capture3(RbConfig.ruby, EVIDENCE_TOOL, *args, stdin_data: stdin_data)
end

def run_retire(stage, payload)
  Open3.capture3(RbConfig.ruby, RETIRE_TOOL, stage, stdin_data: JSON.generate(payload))
end

def deep_copy(value)
  JSON.parse(JSON.generate(value))
end

def check_refusal!(out, err, status, code, id, label, text = nil, program = nil)
  detail = parse_json!(out, label)
  keys = %w[format program command ok code id text action exit]
  check!(detail.keys.sort == keys.sort, "#{label} refusal keys are wrong: #{detail.keys.inspect}")
  check!(status.exitstatus == code && err.empty? && detail["ok"] == false &&
         detail["code"] == code && detail["id"] == id && detail["exit"] == code &&
         (program.nil? || detail["program"] == program) &&
         (text.nil? || detail["text"] == text),
         "#{label} refusal is wrong: #{out} #{err}")
  check!(!out.include?("ghp_") && !out.include?("/private/synthetic") &&
         !out.include?("independent observer"),
         "#{label} refusal leaked input evidence")
  detail
end

def evidence_refusal_case!(work, command, doc, label, code, id, text)
  path = File.join(work, "#{label}.json")
  File.binwrite(path, JSON.generate(doc))
  before = Digest::SHA256.file(path).hexdigest
  out, err, status = run_evidence(command, "--file", path, "--json")
  check_refusal!(out, err, status, code, id, label, text, "ug-evidence")
  check!(Digest::SHA256.file(path).hexdigest == before, "#{label} changed its evidence file")
  path
end

def host_inventory
  methods = {
    "identity" => "copy",
    "installation" => "recreate",
    "files" => "copy",
    "clients" => "exclude",
    "workflows" => "copy"
  }
  items = methods.each_with_index.map do |(group, method_name), index|
    name = "#{group}-item"
    item = {
      "name" => name,
      "group" => group,
      "owner" => "owner-#{group}",
      "source" => "/srv/#{name}",
      "destination" => "/backup/#{name}",
      "bytes" => 10 + index,
      "sha256" => format("%064x", index + 1),
      "mode" => "0600",
      "consumers" => ["consumer-#{group}"],
      "method" => method_name,
      "verification" => "verified #{name}",
      "rollback" => "rollback #{name}"
    }
    if method_name == "exclude"
      item["reason"] = "rebuildable"
      item["replacement"] = "rebuilt from source"
      item["replacement_verified"] = true
    end
    item
  end
  {
    "observed" => items.map { |item| item["name"] },
    "items" => items,
    "census_complete" => true,
    "consistent_copy" => true,
    "originals_intact" => true,
    "separate_logins" => true,
    "single_writer" => true
  }
end

def sample_baseline
  {
    "format" => 1,
    "plan" => ["1.1", "1.2"],
    "breaks" => {
      "1.1" => "break for case 1.1",
      "1.2" => "break for case 1.2"
    },
    "records" => [
      {"id" => "1.1", "phase" => "baseline", "exit" => 0, "observed" => true},
      {"id" => "1.2", "phase" => "baseline", "exit" => 0, "observed" => true},
      {"id" => "1.1", "phase" => "break", "exit" => 1, "observed" => true, "caught" => true},
      {"id" => "1.2", "phase" => "break", "exit" => 1, "observed" => true, "caught" => true}
    ]
  }
end

def sample_review
  {
    "format" => 1,
    "build" => {
      "revision" => "rev-1",
      "digest" => "c" * 64,
      "environment" => "darwin-arm64 bash 3.2",
      "inputs_digest" => "d" * 64
    },
    "proof" => {
      "class" => "installed",
      "revision" => "rev-1",
      "digest" => "c" * 64,
      "environment" => "darwin-arm64 bash 3.2",
      "attempt" => 2,
      "exit" => 0,
      "cause" => "none",
      "action" => "none",
      "effect" => "receiver saw one marker",
      "observer" => "independent observer",
      "receiver_effect" => 1,
      "diff_digest" => "b" * 64,
      "cleanup" => "completed",
      "observed" => true,
      "leak_free" => true,
      "diff_comparison" => true
    },
    "attempts" => [
      {"attempt" => 1, "exit" => 1},
      {"attempt" => 2, "exit" => 0}
    ],
    "reviewer" => "independent reviewer"
  }
end

def parse_json!(text, label)
  JSON.parse(text)
rescue JSON::ParserError
  abort "#{label}: output is not valid JSON: #{text.inspect}"
end

def write_file(path, content, mode)
  File.binwrite(path, content)
  File.chmod(mode, path)
end

def build_tree(root)
  FileUtils.mkdir_p(File.join(root, "data", "nested"))
  FileUtils.mkdir_p(File.join(root, "jobs"))
  FileUtils.mkdir_p(File.join(root, "customizations"))
  write_file(File.join(root, "data", "notes.txt"), "alpha\n", 0o600)
  write_file(File.join(root, "data", ".hidden"), "hidden\n", 0o640)
  write_file(File.join(root, "data", "nested", "state.bin"), "state\0bytes", 0o644)
  File.symlink("notes.txt", File.join(root, "data", "latest"))
  write_file(File.join(root, "jobs", "backup.plist"), "job-body\n", 0o644)
  write_file(File.join(root, "customizations", "settings.yml"), "theme: dark\n", 0o600)
end

def tree_state(root)
  entries = []
  walk = lambda do |dir, rel|
    Dir.children(dir).sort.each do |name|
      full = File.join(dir, name)
      relative = rel.empty? ? name : "#{rel}/#{name}"
      st = File.lstat(full)
      kind = if st.symlink?
               "l"
             elsif st.directory?
               "d"
             else
               "f"
             end
      detail = if st.symlink?
                 File.readlink(full)
               elsif st.file?
                 Digest::SHA256.file(full).hexdigest
               else
                 ""
               end
      entries << [relative, kind, format("%04o", st.mode & 0o7777), st.size, st.mtime.to_i, detail]
      walk.call(full, relative) if st.directory? && !st.symlink?
    end
  end
  walk.call(root, "")
  entries
end

def tree_shape(root)
  tree_state(root).map do |entry|
    size = entry[1] == "d" ? 0 : entry[3]
    [entry[0], entry[1], entry[2], size, entry[5]]
  end
end

def tree_owners(root)
  entries = []
  walk = lambda do |dir, rel|
    Dir.children(dir).sort.each do |name|
      full = File.join(dir, name)
      relative = rel.empty? ? name : "#{rel}/#{name}"
      st = File.lstat(full)
      entries << [relative, st.uid, st.gid]
      walk.call(full, relative) if st.directory? && !st.symlink?
    end
  end
  walk.call(root, "")
  entries
end

def scan_root(root, inactive_since, now = NOW)
  out, err, status = run_tool("scan", "--root", root, "--inactive-since", inactive_since.to_s,
                              "--now", now.to_s, "--json")
  check!(status.exitstatus == 0 && err.empty?,
         "scan failed: exit #{status.exitstatus}, out #{out.inspect}, err #{err.inspect}")
  parse_json!(out, "scan")
end

def base_evidence(manifest, inactive_since, now = NOW)
  total = manifest["items"].select { |item| item["kind"] == "file" }.sum { |item| item["bytes"] }
  {
    "manifest_sha256" => manifest["manifest_sha256"],
    "inactive_since" => inactive_since,
    "backup" => {
      "sha256" => BACKUP_SHA,
      "verified_at" => now - (95 * DAY),
      "independent" => true,
      "encrypted" => true,
      "protected" => true
    },
    "restore" => {
      "sha256" => BACKUP_SHA,
      "accepted_at" => now - (90 * DAY),
      "fresh_root" => true,
      "original_absent" => true,
      "launches_disabled" => true,
      "reauthorization_required" => true,
      "stores_reopened" => true,
      "metadata_matches" => true,
      "workflow_passed" => true,
      "free_bytes" => (total * 2) + 1,
      "required_bytes" => total
    }
  }
end

def check_evidence_refusal!(out, err, status, code, id, text, label)
  detail = parse_json!(out, label)
  check!(status.exitstatus == code && err.empty? && detail["ok"] == false &&
         detail["code"] == code && detail["id"] == id && detail["text"] == text,
         "#{label} refusal is wrong: #{out} #{err}")
  check!(!out.include?("ghp_") && !out.include?("/private/synthetic") &&
         !out.include?("independent observer"),
         "#{label} refusal leaked input evidence")
end

if wanted?("scan")
  Dir.mktmpdir("ug-inventory-scan.") do |work|
    root = File.join(work, "root")
    FileUtils.mkdir_p(root)
    build_tree(root)
    before = tree_state(root)
    inactive = NOW - (10 * DAY)
    manifest = scan_root(root, inactive)
    check!(manifest["format"] == 1 && manifest["program"] == "ug-inventory" &&
           manifest["command"] == "scan" && manifest["ok"] == true &&
           manifest["complete"] == true && manifest["preserve"] == true,
           "scan result is not a complete preserved manifest")
    check!(manifest["inactive_since"] == inactive && manifest["hold_until"] == inactive + HOLD &&
           manifest["hold_active"] == true,
           "scan does not report the 30-day inactive hold")
    check!(manifest["manifest_sha256"].is_a?(String) && manifest["manifest_sha256"].match?(/\A[0-9a-f]{64}\z/),
           "manifest has no sha256 digest")
    items = manifest["items"]
    check!(items.is_a?(Array) && items.length == 7, "scan did not list every item in the three categories")
    notes = items.find { |item| item["category"] == "data" && item["name"] == "notes.txt" }
    check!(notes && notes["kind"] == "file" && notes["bytes"] == 6 && notes["mode"] == "0600" &&
           notes["uid"] == Process.uid && notes["gid"] == Process.gid &&
           notes["sha256"] == Digest::SHA256.hexdigest("alpha\n"),
           "data file hash or metadata is wrong")
    check!(items.any? { |item| item["category"] == "data" && item["name"] == ".hidden" },
           "hidden file is missing from the inventory")
    link = items.find { |item| item["category"] == "data" && item["name"] == "latest" }
    check!(link && link["kind"] == "symlink" && link["target"] == "notes.txt" &&
           link["sha256"] == Digest::SHA256.hexdigest("notes.txt"),
           "symlink target or hash is wrong")
    job = items.find { |item| item["category"] == "jobs" && item["name"] == "backup.plist" }
    custom = items.find { |item| item["category"] == "customizations" && item["name"] == "settings.yml" }
    check!(job && job["sha256"] == Digest::SHA256.hexdigest("job-body\n"), "job hash is wrong")
    check!(custom && custom["sha256"] == Digest::SHA256.hexdigest("theme: dark\n"),
           "customization hash is wrong")
    check!(tree_state(root) == before, "scan changed the inventory root")
    check!(manifest == scan_root(root, inactive), "scan is not deterministic")

    old_inactive = NOW - (31 * DAY)
    expired = scan_root(root, old_inactive)
    check!(expired["hold_until"] == old_inactive + HOLD && expired["hold_active"] == false &&
           expired["preserve"] == true, "expired inactive hold was not kept as review-only")

    Dir.mktmpdir("ug-inventory-empty.") do |empty|
      out, err, status = run_tool("scan", "--root", empty, "--inactive-since", inactive.to_s,
                                  "--now", NOW.to_s, "--json")
      detail = parse_json!(out, "incomplete scan")
      check!(status.exitstatus == 76 && err.empty? && detail["ok"] == false &&
             detail["code"] == 76 && detail["id"] == "incomplete" &&
             detail["text"] == "incomplete inventory",
             "incomplete scan did not return a safe structured refusal")
      check!(!out.include?(empty), "refusal leaked the inventory path")
    end
  end
  puts "ok scan"
end

if wanted?("verify")
  Dir.mktmpdir("ug-inventory-verify.") do |work|
    original = File.join(work, "original")
    restored = File.join(work, "restored")
    private_dir = File.join(work, "private")
    FileUtils.mkdir_p(original)
    FileUtils.mkdir_p(restored)
    FileUtils.mkdir_p(private_dir)
    build_tree(original)
    build_tree(restored)
    inactive = NOW - (10 * DAY)
    manifest = scan_root(original, inactive)
    manifest_path = File.join(private_dir, "manifest.json")
    evidence_path = File.join(private_dir, "evidence.json")
    File.binwrite(manifest_path, JSON.generate(manifest))
    evidence = base_evidence(manifest, inactive)
    File.binwrite(evidence_path, JSON.generate(evidence))
    before_original = tree_state(original)
    before_restored = tree_state(restored)
    before_private = [Digest::SHA256.file(manifest_path).hexdigest,
                      Digest::SHA256.file(evidence_path).hexdigest]

    out, err, status = run_tool("verify", "--manifest", manifest_path, "--root", restored,
                                "--evidence", evidence_path, "--now", NOW.to_s, "--json")
    result = parse_json!(out, "verify")
    total = manifest["items"].select { |item| item["kind"] == "file" }.sum { |item| item["bytes"] }
    check!(status.exitstatus == 0 && err.empty? && result["ok"] == true &&
           result["command"] == "verify" && result["restore_accepted"] == true &&
           result["manifest_sha256"] == manifest["manifest_sha256"] &&
           result["backup_sha256"] == BACKUP_SHA && result["items"] == manifest["items"].length &&
           result["bytes"] == total && result["preserve"] == true,
           "isolated restore was not accepted: #{out} #{err}")
    check!(tree_state(original) == before_original && tree_state(restored) == before_restored,
           "verify changed an inventory tree")
    check!([Digest::SHA256.file(manifest_path).hexdigest,
            Digest::SHA256.file(evidence_path).hexdigest] == before_private,
           "verify changed the manifest or evidence")

    write_file(File.join(restored, "data", "notes.txt"), "omega\n", 0o600)
    tampered = tree_state(restored)
    out, err, status = run_tool("verify", "--manifest", manifest_path, "--root", restored,
                                "--evidence", evidence_path, "--now", NOW.to_s, "--json")
    detail = parse_json!(out, "tampered verify")
    check!(status.exitstatus == 77 && err.empty? && detail["ok"] == false &&
           detail["code"] == 77 && detail["id"] == "metadata_mismatch",
           "changed restored content was not refused as metadata mismatch: #{out} #{err}")
    check!(!out.include?(restored) && !out.include?(original) && !out.include?("omega"),
           "restore refusal leaked a path or the restored content")
    check!(tree_state(original) == before_original && tree_state(restored) == tampered,
           "refused verify changed an inventory tree")

    broken = JSON.parse(JSON.generate(evidence))
    broken["restore"]["workflow_passed"] = false
    broken_path = File.join(private_dir, "broken.json")
    File.binwrite(broken_path, JSON.generate(broken))
    out, err, status = run_tool("verify", "--manifest", manifest_path, "--root", restored,
                                "--evidence", broken_path, "--now", NOW.to_s, "--json")
    detail = parse_json!(out, "workflow verify")
    check!(status.exitstatus == 1 && err.empty? && detail["id"] == "workflow_failed",
           "failed workflow was not refused with exit 1: #{out} #{err}")
    check!(tree_state(restored) == tampered, "failed workflow verify changed the restored tree")
  end
  puts "ok verify"
end

if wanted?("retire")
  Dir.mktmpdir("ug-inventory-retire.") do |work|
    original = File.join(work, "original")
    restored = File.join(work, "restored")
    private_dir = File.join(work, "private")
    FileUtils.mkdir_p(original)
    FileUtils.mkdir_p(restored)
    FileUtils.mkdir_p(private_dir)
    build_tree(original)
    build_tree(restored)
    inactive = NOW - (40 * DAY)
    manifest = scan_root(original, inactive)
    manifest_path = File.join(private_dir, "manifest.json")
    File.binwrite(manifest_path, JSON.generate(manifest))
    before_original = tree_state(original)
    before_restored = tree_state(restored)

    recent = base_evidence(manifest, inactive)
    recent["old_account"] = "alice-old"
    recent["handovers"] = [NOW - (50 * DAY), NOW - (2 * DAY)]
    recent["switch_complete"] = true
    recent["independent_operation"] = true
    recent["unresolved_failures"] = []
    recent["approval"] = {
      "action" => "remove", "account" => "alice-old",
      "sha256" => BACKUP_SHA, "approved_at" => NOW - DAY
    }
    recent_path = File.join(private_dir, "recent.json")
    File.binwrite(recent_path, JSON.generate(recent))
    out, err, status = run_tool("retire", "--manifest", manifest_path, "--root", restored,
                                "--evidence", recent_path, "--now", NOW.to_s, "--json")
    detail = parse_json!(out, "hold retire")
    check!(status.exitstatus == 76 && err.empty? && detail["ok"] == false &&
           detail["code"] == 76 && detail["id"] == "hold" &&
           detail["text"] == "30-day hold",
           "recent handover did not keep the 30-day hold: #{out} #{err}")
    check!(tree_state(original) == before_original && tree_state(restored) == before_restored,
           "held retirement changed an inventory tree")

    passed = base_evidence(manifest, inactive)
    passed["old_account"] = "alice-old"
    passed["handovers"] = [NOW - (50 * DAY), NOW - (35 * DAY)]
    passed["switch_complete"] = true
    passed["independent_operation"] = true
    passed["unresolved_failures"] = []
    passed["backup"]["verified_at"] = NOW - (30 * DAY)
    passed["restore"]["accepted_at"] = NOW - (25 * DAY)
    passed_path = File.join(private_dir, "passed.json")
    File.binwrite(passed_path, JSON.generate(passed))
    out, err, status = run_tool("retire", "--manifest", manifest_path, "--root", restored,
                                "--evidence", passed_path, "--now", NOW.to_s, "--json")
    detail = parse_json!(out, "approval retire")
    check!(status.exitstatus == 2 && err.empty? && detail["id"] == "owner_approval" &&
           detail["text"] == "explicit owner approval",
           "missing owner approval was not refused: #{out} #{err}")

    passed["approval"] = {
      "action" => "remove", "account" => "alice-old",
      "sha256" => BACKUP_SHA, "approved_at" => NOW - (4 * DAY)
    }
    File.binwrite(passed_path, JSON.generate(passed))
    before_private = tree_state(private_dir)
    out, err, status = run_tool("retire", "--manifest", manifest_path, "--root", restored,
                                "--evidence", passed_path, "--now", NOW.to_s, "--json")
    result = parse_json!(out, "passed retire")
    check!(status.exitstatus == 0 && err.empty? && result["ok"] == true &&
           result["state"] == "review" && result["owner_review"] == true &&
           result["remove"] == false && result["restore_accepted"] == true &&
           result["preserve"] == true && result["hold_active"] == false &&
           result["manifest_sha256"] == manifest["manifest_sha256"] &&
           result["backup_sha256"] == BACKUP_SHA,
           "complete retirement evidence did not return a review-only result: #{out} #{err}")
    check!(tree_state(original) == before_original && tree_state(restored) == before_restored,
           "retire changed an inventory tree")
    check!(Dir.children(work).sort == ["original", "private", "restored"],
           "retire created, moved or removed a work item")
    check!(tree_state(private_dir) == before_private, "retire changed private evidence files")
  end
  puts "ok retire"
end

if wanted?("restore")
  Dir.mktmpdir("ug-inventory-restore.") do |work|
    original = File.join(work, "original")
    restored = File.join(work, "restored")
    private_dir = File.join(work, "private")
    FileUtils.mkdir_p(original)
    FileUtils.mkdir_p(private_dir)
    build_tree(original)
    inactive = NOW - (10 * DAY)
    manifest = scan_root(original, inactive)
    manifest_path = File.join(private_dir, "manifest.json")
    evidence_path = File.join(private_dir, "evidence.json")
    File.binwrite(manifest_path, JSON.generate(manifest))
    evidence = base_evidence(manifest, inactive)
    File.binwrite(evidence_path, JSON.generate(evidence))
    before_original = tree_state(original)
    before_private = [Digest::SHA256.file(manifest_path).hexdigest,
                      Digest::SHA256.file(evidence_path).hexdigest]
    total = manifest["items"].select { |item| item["kind"] == "file" }.sum { |item| item["bytes"] }

    out, err, status = run_tool("restore", "--manifest", manifest_path, "--source", original,
                                "--target", restored, "--evidence", evidence_path,
                                "--now", NOW.to_s, "--json")
    result = parse_json!(out, "restore")
    check!(status.exitstatus == 0 && err.empty? && result["ok"] == true &&
           result["command"] == "restore" && result["restored"] == true &&
           result["restore_accepted"] == true && result["target_verified"] == true &&
           result["source_preserved"] == true && result["preserve"] == true &&
           result["remove"] == false &&
           result["manifest_sha256"] == manifest["manifest_sha256"] &&
           result["backup_sha256"] == BACKUP_SHA &&
           result["items"] == manifest["items"].length && result["bytes"] == total,
           "restore copy was not accepted: #{out} #{err}")
    check!(tree_state(original) == before_original, "restore changed the source tree")
    check!([Digest::SHA256.file(manifest_path).hexdigest,
            Digest::SHA256.file(evidence_path).hexdigest] == before_private,
           "restore changed the manifest or evidence")
    check!(Dir.exist?(restored), "restore did not create the target")
    check!(tree_shape(restored) == tree_shape(original),
           "restored content does not match the source shape")
    check!(tree_owners(restored) == tree_owners(original),
           "restored content does not match the source owners")

    out, err, status = run_tool("verify", "--manifest", manifest_path, "--root", restored,
                                "--evidence", evidence_path, "--now", NOW.to_s, "--json")
    verified = parse_json!(out, "restore verify")
    check!(status.exitstatus == 0 && err.empty? && verified["ok"] == true &&
           verified["command"] == "verify",
           "isolated restore verification failed: #{out} #{err}")

    space = JSON.parse(JSON.generate(evidence))
    space["restore"]["required_bytes"] = total - 1
    space["restore"]["free_bytes"] = total
    space_path = File.join(private_dir, "space.json")
    File.binwrite(space_path, JSON.generate(space))
    no_space = File.join(work, "no-space")
    out, err, status = run_tool("restore", "--manifest", manifest_path, "--source", original,
                                "--target", no_space, "--evidence", space_path,
                                "--now", NOW.to_s, "--json")
    detail = parse_json!(out, "restore free space")
    check!(status.exitstatus == 76 && err.empty? && detail["ok"] == false &&
           detail["code"] == 76 && detail["id"] == "free_space" &&
           detail["text"] == "free space",
           "insufficient restore space was not refused: #{out} #{err}")
    check!(!File.exist?(no_space) && !File.symlink?(no_space), "refused restore created the target")
    check!(tree_state(original) == before_original, "refused restore changed the source tree")

    tampered = File.join(work, "tampered")
    FileUtils.mkdir_p(tampered)
    build_tree(tampered)
    write_file(File.join(tampered, "data", "notes.txt"), "changed\n", 0o600)
    before_tampered = tree_state(tampered)
    changed = tree_shape(tampered).zip(tree_shape(original)).select { |left, right| left != right }
    check!(changed.length == 1 && changed[0][0][0] == "data/notes.txt",
           "tampered source has more than the deliberate change")
    blocked = File.join(work, "blocked")
    out, err, status = run_tool("restore", "--manifest", manifest_path, "--source", tampered,
                                "--target", blocked, "--evidence", evidence_path,
                                "--now", NOW.to_s, "--json")
    detail = parse_json!(out, "restore tampered source")
    check!(status.exitstatus == 77 && err.empty? && detail["ok"] == false &&
           detail["code"] == 77 && detail["id"] == "metadata_mismatch",
           "tampered source was not refused: #{out} #{err}")
    check!(!File.exist?(blocked) && !File.symlink?(blocked),
           "refused tampered restore created the target")
    check!(tree_state(tampered) == before_tampered,
           "refused tampered restore changed the tampered source")
    check!(tree_state(original) == before_original,
           "refused tampered restore changed the original tree")
    check!([Digest::SHA256.file(manifest_path).hexdigest,
            Digest::SHA256.file(evidence_path).hexdigest] == before_private,
           "refused restore changed the manifest or evidence")
    check!(Dir.children(work).sort == ["original", "private", "restored", "tampered"],
           "restore created, moved or removed a work item")
  end
  puts "ok restore"
end

if wanted?("preserve")
  Dir.mktmpdir("ug-inventory-preserve.") do |work|
    original = File.join(work, "original")
    private_dir = File.join(work, "private")
    FileUtils.mkdir_p(original)
    FileUtils.mkdir_p(private_dir)
    build_tree(original)
    inactive = NOW - (10 * DAY)
    manifest = scan_root(original, inactive)
    check!(manifest["hold_until"] == inactive + HOLD && manifest["hold_active"] == true,
           "scan did not report the active 30-day hold")
    manifest_path = File.join(private_dir, "manifest.json")
    evidence_path = File.join(private_dir, "evidence.json")
    File.binwrite(manifest_path, JSON.generate(manifest))
    File.binwrite(evidence_path, JSON.generate(base_evidence(manifest, inactive)))
    before_original = tree_state(original)

    copied = File.join(work, "copied")
    out, err, status = run_tool("restore", "--manifest", manifest_path, "--source", original,
                                "--target", copied, "--evidence", evidence_path,
                                "--now", NOW.to_s, "--json")
    result = parse_json!(out, "hold restore")
    check!(status.exitstatus == 0 && err.empty? && result["ok"] == true &&
           result["hold_until"] == inactive + HOLD && result["hold_active"] == true &&
           result["preserve"] == true && result["source_preserved"] == true &&
           result["remove"] == false && result["restored"] == true,
           "restore did not keep the active 30-day hold: #{out} #{err}")
    check!(tree_state(original) == before_original, "restore changed the source tree")
    out, err, status = run_tool("verify", "--manifest", manifest_path, "--root", copied,
                                "--evidence", evidence_path, "--now", NOW.to_s, "--json")
    verified = parse_json!(out, "copied verify")
    check!(status.exitstatus == 0 && err.empty? && verified["ok"] == true &&
           verified["command"] == "verify",
           "copied target was not verified: #{out} #{err}")

    occupied = File.join(work, "occupied")
    FileUtils.mkdir_p(occupied)
    write_file(File.join(occupied, "keep.txt"), "keep\n", 0o644)
    before_occupied = tree_state(occupied)
    out, err, status = run_tool("restore", "--manifest", manifest_path, "--source", original,
                                "--target", occupied, "--evidence", evidence_path,
                                "--now", NOW.to_s, "--json")
    detail = parse_json!(out, "occupied restore")
    check!(status.exitstatus == 76 && err.empty? && detail["ok"] == false &&
           detail["code"] == 76 && detail["id"] == "target_exists" &&
           detail["text"] == "restore target already exists",
           "existing restore target was not refused: #{out} #{err}")
    check!(tree_state(occupied) == before_occupied, "refused restore changed the existing target")
    check!(tree_state(original) == before_original, "refused restore changed the source tree")

    inside = File.join(original, "inside")
    out, err, status = run_tool("restore", "--manifest", manifest_path, "--source", original,
                                "--target", inside, "--evidence", evidence_path,
                                "--now", NOW.to_s, "--json")
    detail = parse_json!(out, "overlap restore")
    check!(status.exitstatus == 76 && err.empty? && detail["ok"] == false &&
           detail["code"] == 76 && detail["id"] == "unsafe_restore",
           "overlapping restore target was not refused: #{out} #{err}")
    check!(!File.exist?(inside) && !File.symlink?(inside),
           "refused overlapping restore created the target")
    check!(tree_state(original) == before_original,
           "refused overlapping restore changed the source tree")

    old_inactive = NOW - (40 * DAY)
    old_manifest = scan_root(original, old_inactive)
    check!(old_manifest["hold_until"] == old_inactive + HOLD &&
           old_manifest["hold_active"] == false,
           "expired inactive hold was not reported as expired")
    old_manifest_path = File.join(private_dir, "expired-manifest.json")
    old_evidence_path = File.join(private_dir, "expired-evidence.json")
    File.binwrite(old_manifest_path, JSON.generate(old_manifest))
    File.binwrite(old_evidence_path, JSON.generate(base_evidence(old_manifest, old_inactive)))
    later = File.join(work, "later")
    out, err, status = run_tool("restore", "--manifest", old_manifest_path, "--source", original,
                                "--target", later, "--evidence", old_evidence_path,
                                "--now", NOW.to_s, "--json")
    result = parse_json!(out, "expired hold restore")
    check!(status.exitstatus == 0 && err.empty? && result["ok"] == true &&
           result["hold_until"] == old_inactive + HOLD && result["hold_active"] == false &&
           result["preserve"] == true && result["source_preserved"] == true &&
           result["remove"] == false,
           "expired hold restore was not accepted as review-only: #{out} #{err}")
    check!(tree_state(original) == before_original, "expired hold restore changed the source tree")
    check!(Dir.exist?(copied) && Dir.exist?(occupied) && Dir.exist?(later),
           "restore removed or moved an existing target")
    check!(tree_state(occupied) == before_occupied, "later restore changed the occupied target")
    check!(Dir.children(work).sort == ["copied", "later", "occupied", "original", "private"],
           "preserve created, moved or removed a work item")
  end
  puts "ok preserve"
end

if wanted?("evidence")
  Dir.mktmpdir("ug-evidence.") do |work|
    baseline = {
      "format" => 1,
      "plan" => ["1.1", "1.2"],
      "breaks" => {
        "1.1" => "break for case 1.1",
        "1.2" => "break for case 1.2"
      },
      "records" => [
        {"id" => "1.1", "phase" => "baseline", "exit" => 0, "observed" => true},
        {"id" => "1.2", "phase" => "baseline", "exit" => 0, "observed" => true},
        {"id" => "1.1", "phase" => "break", "exit" => 1, "observed" => true, "caught" => true},
        {"id" => "1.2", "phase" => "break", "exit" => 1, "observed" => true, "caught" => true}
      ]
    }
    baseline_path = File.join(work, "baseline.json")
    File.binwrite(baseline_path, JSON.generate(baseline))
    before_baseline = Digest::SHA256.file(baseline_path).hexdigest
    out, err, status = run_evidence("baseline", "--file", baseline_path, "--json")
    result = parse_json!(out, "baseline")
    check!(status.exitstatus == 0 && err.empty? && result["ok"] == true &&
           result["command"] == "baseline" && result["planned"] == 2 &&
           result["passed"] == 2 && result["breaks_caught"] == 2,
           "valid baseline was not accepted: #{out} #{err}")
    check!(Digest::SHA256.file(baseline_path).hexdigest == before_baseline,
           "baseline changed its evidence file")

    failed_baseline = JSON.parse(JSON.generate(baseline))
    failed_baseline["records"] = [
      {"id" => "1.1", "phase" => "baseline", "exit" => 1, "observed" => true},
      {"id" => "1.2", "phase" => "baseline", "exit" => 0, "observed" => true},
      {"id" => "1.1", "phase" => "break", "exit" => 0, "observed" => true, "caught" => true},
      {"id" => "1.2", "phase" => "break", "exit" => 0, "observed" => true, "caught" => true}
    ]
    failed_baseline_path = File.join(work, "baseline-failed.json")
    File.binwrite(failed_baseline_path, JSON.generate(failed_baseline))
    out, err, status = run_evidence("baseline", "--file", failed_baseline_path, "--json")
    detail = parse_json!(out, "failed baseline")
    check!(status.exitstatus == 1 && err.empty? && detail["ok"] == false &&
           detail["code"] == 1 && detail["id"] == "baseline_failed" &&
           detail["text"] == "baseline failed",
           "failed baseline did not stop the gate: #{out} #{err}")

    early_baseline = JSON.parse(JSON.generate(baseline))
    early_baseline["records"] = [
      {"id" => "1.1", "phase" => "break", "exit" => 1, "observed" => true, "caught" => true},
      {"id" => "1.1", "phase" => "baseline", "exit" => 0, "observed" => true},
      {"id" => "1.2", "phase" => "baseline", "exit" => 0, "observed" => true},
      {"id" => "1.2", "phase" => "break", "exit" => 1, "observed" => true, "caught" => true}
    ]
    early_baseline_path = File.join(work, "baseline-early.json")
    File.binwrite(early_baseline_path, JSON.generate(early_baseline))
    out, err, status = run_evidence("baseline", "--file", early_baseline_path, "--json")
    detail = parse_json!(out, "early break baseline")
    check!(status.exitstatus == 66 && err.empty? && detail["ok"] == false &&
           detail["code"] == 66 && detail["id"] == "baseline_incomplete" &&
           detail["text"] == "baseline incomplete",
           "a break before the baseline passed was not refused: #{out} #{err}")

    escaped_baseline = JSON.parse(JSON.generate(baseline))
    escaped_baseline["records"][3]["caught"] = false
    escaped_baseline_path = File.join(work, "baseline-escaped.json")
    File.binwrite(escaped_baseline_path, JSON.generate(escaped_baseline))
    out, err, status = run_evidence("baseline", "--file", escaped_baseline_path, "--json")
    detail = parse_json!(out, "escaped break baseline")
    check!(status.exitstatus == 65 && err.empty? && detail["ok"] == false &&
           detail["code"] == 65 && detail["id"] == "escaped_break" &&
           detail["text"] == "still passes with the break",
           "an escaped break did not fail the baseline gate: #{out} #{err}")

    shared_baseline = JSON.parse(JSON.generate(baseline))
    shared_baseline["breaks"] = {"1.1" => "same break", "1.2" => "same break"}
    shared_baseline_path = File.join(work, "baseline-shared.json")
    File.binwrite(shared_baseline_path, JSON.generate(shared_baseline))
    out, err, status = run_evidence("baseline", "--file", shared_baseline_path, "--json")
    detail = parse_json!(out, "shared break baseline")
    check!(status.exitstatus == 66 && err.empty? && detail["ok"] == false &&
           detail["code"] == 66 && detail["id"] == "missing_isolated_break" &&
           detail["text"] == "missing isolated break",
           "shared break definitions were not refused: #{out} #{err}")

    review = {
      "format" => 1,
      "build" => {
        "revision" => "rev-1",
        "digest" => "c" * 64,
        "environment" => "darwin-arm64 bash 3.2",
        "inputs_digest" => "d" * 64
      },
      "proof" => {
        "class" => "installed",
        "revision" => "rev-1",
        "digest" => "c" * 64,
        "environment" => "darwin-arm64 bash 3.2",
        "attempt" => 2,
        "exit" => 0,
        "cause" => "none",
        "action" => "none",
        "effect" => "receiver saw one marker",
        "observer" => "independent observer",
        "receiver_effect" => 1,
        "diff_digest" => "b" * 64,
        "cleanup" => "completed",
        "observed" => true,
        "leak_free" => true,
        "diff_comparison" => true
      },
      "attempts" => [
        {"attempt" => 1, "exit" => 1},
        {"attempt" => 2, "exit" => 0}
      ],
      "reviewer" => "independent reviewer"
    }
    review_path = File.join(work, "review.json")
    File.binwrite(review_path, JSON.generate(review))
    before_review = Digest::SHA256.file(review_path).hexdigest
    out, err, status = run_evidence("review", "--file", review_path, "--head", "rev-1",
                                    "--build-digest", "c" * 64, "--json")
    result = parse_json!(out, "review")
    check!(status.exitstatus == 0 && err.empty? && result["ok"] == true &&
           result["command"] == "review" && result["revision"] == "rev-1" &&
           result["digest"] == "c" * 64 &&
           result["environment"] == "darwin-arm64 bash 3.2" &&
           result["attempt"] == 2 && result["class"] == "installed" &&
           result["diff_comparison"] == true && result["cleanup"] == "completed",
           "valid build review was not accepted: #{out} #{err}")
    check!(Digest::SHA256.file(review_path).hexdigest == before_review,
           "review changed its evidence file")
    check!(!out.include?("ghp_") && !out.include?("/private/synthetic") &&
           !out.include?("independent observer"),
           "successful review leaked input evidence")

    unit_review = JSON.parse(JSON.generate(review))
    unit_review["proof"]["class"] = "unit"
    unit_review_path = File.join(work, "review-unit.json")
    File.binwrite(unit_review_path, JSON.generate(unit_review))
    out, err, status = run_evidence("review", "--file", unit_review_path, "--head", "rev-1",
                                    "--build-digest", "c" * 64, "--json")
    check_evidence_refusal!(out, err, status, 76, "installed_proof", "installed proof", "unit proof")

    out, err, status = run_evidence("review", "--file", review_path, "--head", "rev-2",
                                    "--build-digest", "c" * 64, "--json")
    check_evidence_refusal!(out, err, status, 76, "another_revision", "another revision", "head revision")

    out, err, status = run_evidence("review", "--file", review_path, "--head", "rev-1",
                                    "--build-digest", "e" * 64, "--json")
    check_evidence_refusal!(out, err, status, 76, "another_build", "another build", "build digest")

    missing_effect = JSON.parse(JSON.generate(review))
    missing_effect["proof"].delete("effect")
    missing_effect_path = File.join(work, "review-missing-effect.json")
    File.binwrite(missing_effect_path, JSON.generate(missing_effect))
    out, err, status = run_evidence("review", "--file", missing_effect_path, "--head", "rev-1",
                                    "--build-digest", "c" * 64, "--json")
    check_evidence_refusal!(out, err, status, 76, "missing_outcome", "missing outcome field",
                            "missing outcome")

    mismatched = JSON.parse(JSON.generate(review))
    mismatched["proof"]["observed"] = false
    mismatched_path = File.join(work, "review-observed.json")
    File.binwrite(mismatched_path, JSON.generate(mismatched))
    out, err, status = run_evidence("review", "--file", mismatched_path, "--head", "rev-1",
                                    "--build-digest", "c" * 64, "--json")
    check_evidence_refusal!(out, err, status, 76, "side_effect_mismatch",
                            "side effect mismatch", "side effect mismatch")

    no_diff = JSON.parse(JSON.generate(review))
    no_diff["proof"]["diff_comparison"] = false
    no_diff_path = File.join(work, "review-diff.json")
    File.binwrite(no_diff_path, JSON.generate(no_diff))
    out, err, status = run_evidence("review", "--file", no_diff_path, "--head", "rev-1",
                                    "--build-digest", "c" * 64, "--json")
    check_evidence_refusal!(out, err, status, 76, "diff_comparison", "diff comparison",
                            "diff comparison")

    missing_attempt = JSON.parse(JSON.generate(review))
    missing_attempt["attempts"] = [{"attempt" => 2, "exit" => 0}]
    missing_attempt_path = File.join(work, "review-attempts.json")
    File.binwrite(missing_attempt_path, JSON.generate(missing_attempt))
    out, err, status = run_evidence("review", "--file", missing_attempt_path, "--head", "rev-1",
                                    "--build-digest", "c" * 64, "--json")
    check_evidence_refusal!(out, err, status, 76, "missing_attempt", "failed attempt missing",
                            "missing attempt")

    malformed_path = File.join(work, "review-malformed.json")
    File.binwrite(malformed_path, "{not json")
    out, err, status = run_evidence("review", "--file", malformed_path, "--head", "rev-1",
                                    "--build-digest", "c" * 64, "--json")
    check_evidence_refusal!(out, err, status, 78, "invalid_evidence", "not valid evidence",
                            "malformed evidence")

    check!(Digest::SHA256.file(review_path).hexdigest == before_review,
           "review refusals changed the evidence file")
    check!(Digest::SHA256.file(baseline_path).hexdigest == before_baseline,
           "baseline refusals changed the evidence file")
  end
  puts "ok evidence"
end

if wanted?("manifest")
  Dir.mktmpdir("ug-man.") do |work|
    root = File.join(work, "root")
    FileUtils.mkdir_p(root)
    build_tree(root)
    before_root = tree_state(root)
    data = File.join(root, "data")
    jobs = File.join(root, "jobs")
    custom = File.join(root, "customizations")

    out, err, status = run_tool("scan", "--data", data, "--jobs", jobs,
                                "--customizations", custom, "--now", NOW.to_s, "--json")
    manifest = parse_json!(out, "explicit scan")
    check!(status.exitstatus == 0 && err.empty? && manifest["ok"] == true &&
           manifest["command"] == "scan" && manifest["complete"] == true &&
           manifest["preserve"] == true,
           "explicit root scan failed: #{out} #{err}")
    fields = %w[format program command ok state complete categories items summary inactive_since
                hold_until hold_active preserve manifest_sha256].sort
    check!(manifest.keys.sort == fields,
           "manifest does not have the exact fields: #{manifest.keys.inspect}")
    check!(manifest["inactive_since"].nil? && manifest["hold_until"].nil? &&
           manifest["hold_active"].nil?, "scan without inactive_since reported a hold")
    items = manifest["items"]
    files = items.select { |i| i["kind"] == "file" }
    categories = {}
    %w[data jobs customizations].each do |category|
      own = items.select { |i| i["category"] == category }
      categories[category] = {
        "items" => own.length,
        "files" => own.count { |i| i["kind"] == "file" },
        "dirs" => own.count { |i| i["kind"] == "dir" },
        "symlinks" => own.count { |i| i["kind"] == "symlink" },
        "bytes" => own.select { |i| i["kind"] == "file" }.sum { |i| i["bytes"] }
      }
    end
    expected_summary = {
      "items" => items.length,
      "files" => files.length,
      "dirs" => items.count { |i| i["kind"] == "dir" },
      "symlinks" => items.count { |i| i["kind"] == "symlink" },
      "bytes" => files.sum { |i| i["bytes"] },
      "categories" => categories
    }
    check!(manifest["summary"] == expected_summary,
           "manifest summary does not match the scanned items")
    check!(manifest["manifest_sha256"].match?(/\A[0-9a-f]{64}\z/),
           "manifest has no sha256 digest")
    out, err, status = run_tool("scan", "--root", root, "--now", NOW.to_s, "--json")
    root_manifest = parse_json!(out, "root scan")
    check!(status.exitstatus == 0 && err.empty? && root_manifest == manifest,
           "explicit roots and --root produced different manifests")
    check!(tree_state(root) == before_root, "scan changed the host tree")

    link_root = File.join(work, "link-root")
    File.symlink(root, link_root)
    out, err, status = run_tool("scan", "--root", link_root, "--now", NOW.to_s, "--json")
    check_refusal!(out, err, status, 76, "incomplete", "symlinked root scan",
                   "incomplete inventory", "ug-inventory")
    check!(!out.include?(link_root) && !out.include?(root),
           "symlinked scan refusal leaked a path")

    special = File.join(work, "special")
    FileUtils.mkdir_p(File.join(special, "data"))
    FileUtils.mkdir_p(File.join(special, "jobs"))
    FileUtils.mkdir_p(File.join(special, "customizations"))
    socket_path = File.join(special, "customizations", "sock")
    Dir.chdir(File.dirname(socket_path)) do
      server = UNIXServer.new(File.basename(socket_path))
      server.close
    end
    out, err, status = run_tool("scan", "--root", special, "--now", NOW.to_s, "--json")
    check_refusal!(out, err, status, 77, "unsafe", "special file scan",
                   "inventory holds an unsupported item type", "ug-inventory")
    check!(File.lstat(socket_path).socket?, "refused scan removed the special file")

    out, err, status = run_tool("scan", "--root", root, "--data", data, "--json")
    check_refusal!(out, err, status, 64, "usage", "mixed roots", nil, "ug-inventory")
    out, err, status = run_tool("scan", "--root", root, "--inactive-since", (NOW + DAY).to_s,
                                "--now", NOW.to_s, "--json")
    check_refusal!(out, err, status, 64, "usage", "future inactive", nil, "ug-inventory")

    payload = host_inventory
    out, err, status = run_retire("inventory", payload)
    check!(status.exitstatus == 0 && err.empty? && out == "inventory: passed\n",
           "valid host manifest was not accepted: #{out.inspect} #{err.inspect}")
    unlisted = deep_copy(payload)
    unlisted["observed"] << ".host-volume-state"
    out, err, status = run_retire("inventory", unlisted)
    check!(status.exitstatus == 76 && out.empty? &&
           err.include?("ug-retire-check: unlisted item"),
           "unlisted host data was not refused: #{out.inspect} #{err.inspect}")
    unproven = deep_copy(payload)
    unproven["items"].find { |item| item["method"] == "exclude" }.delete("replacement_verified")
    out, err, status = run_retire("inventory", unproven)
    check!(status.exitstatus == 76 && out.empty? &&
           err.include?("ug-retire-check: exclusion not proven"),
           "unproven exclusion was not refused: #{out.inspect} #{err.inspect}")

    private_dir = File.join(work, "private")
    FileUtils.mkdir_p(private_dir)
    manifest_path = File.join(private_dir, "manifest.json")
    evidence_path = File.join(private_dir, "evidence.json")
    evidence = base_evidence(manifest, nil)
    File.binwrite(manifest_path, JSON.generate(manifest))
    File.binwrite(evidence_path, JSON.generate(evidence))
    before_private = [Digest::SHA256.file(manifest_path).hexdigest,
                      Digest::SHA256.file(evidence_path).hexdigest]
    out, err, status = run_tool("verify", "--manifest", manifest_path, "--root", root,
                                "--evidence", evidence_path, "--now", NOW.to_s, "--json")
    result = parse_json!(out, "manifest verify")
    check!(status.exitstatus == 0 && err.empty? && result["ok"] == true &&
           result["command"] == "verify", "valid manifest was not accepted: #{out} #{err}")

    missing_field = deep_copy(manifest)
    missing_field.delete("hold_active")
    missing_path = File.join(private_dir, "missing-field.json")
    File.binwrite(missing_path, JSON.generate(missing_field))
    out, err, status = run_tool("verify", "--manifest", missing_path, "--root", root,
                                "--evidence", evidence_path, "--now", NOW.to_s, "--json")
    check_refusal!(out, err, status, 77, "metadata_mismatch", "missing manifest field",
                   "manifest is not valid", "ug-inventory")

    bad_digest = deep_copy(manifest)
    bad_digest["manifest_sha256"] = "f" * 64
    bad_digest_path = File.join(private_dir, "bad-digest.json")
    File.binwrite(bad_digest_path, JSON.generate(bad_digest))
    out, err, status = run_tool("verify", "--manifest", bad_digest_path, "--root", root,
                                "--evidence", evidence_path, "--now", NOW.to_s, "--json")
    check_refusal!(out, err, status, 77, "metadata_mismatch", "bad manifest digest",
                   "manifest digest does not match", "ug-inventory")

    bad_summary = deep_copy(manifest)
    bad_summary["summary"]["items"] += 1
    bad_summary_path = File.join(private_dir, "bad-summary.json")
    File.binwrite(bad_summary_path, JSON.generate(bad_summary))
    out, err, status = run_tool("verify", "--manifest", bad_summary_path, "--root", root,
                                "--evidence", evidence_path, "--now", NOW.to_s, "--json")
    check_refusal!(out, err, status, 77, "metadata_mismatch", "bad manifest summary",
                   "manifest summary does not match", "ug-inventory")

    extra_field = deep_copy(manifest)
    extra_field["token"] = "synthetic"
    extra_path = File.join(private_dir, "extra-field.json")
    File.binwrite(extra_path, JSON.generate(extra_field))
    out, err, status = run_tool("verify", "--manifest", extra_path, "--root", root,
                                "--evidence", evidence_path, "--now", NOW.to_s, "--json")
    check_refusal!(out, err, status, 77, "metadata_mismatch", "extra manifest field",
                   "manifest is not valid", "ug-inventory")

    broken_path = File.join(private_dir, "broken.json")
    File.binwrite(broken_path, "{not json")
    out, err, status = run_tool("verify", "--manifest", broken_path, "--root", root,
                                "--evidence", evidence_path, "--now", NOW.to_s, "--json")
    check_refusal!(out, err, status, 76, "manifest", "malformed manifest",
                   "manifest is missing or not valid", "ug-inventory")

    link_manifest = File.join(private_dir, "manifest-link.json")
    File.symlink(manifest_path, link_manifest)
    out, err, status = run_tool("verify", "--manifest", link_manifest, "--root", root,
                                "--evidence", evidence_path, "--now", NOW.to_s, "--json")
    check_refusal!(out, err, status, 76, "manifest", "symlink manifest",
                   "manifest is missing or not valid", "ug-inventory")
    check!(File.symlink?(link_manifest), "refused symlink manifest changed the link")

    absent_path = File.join(private_dir, "absent.json")
    out, err, status = run_tool("verify", "--manifest", absent_path, "--root", root,
                                "--evidence", evidence_path, "--now", NOW.to_s, "--json")
    check_refusal!(out, err, status, 76, "manifest", "absent manifest",
                   "manifest is missing or not valid", "ug-inventory")

    check!(tree_state(root) == before_root, "manifest checks changed the host tree")
    check!(before_private == [Digest::SHA256.file(manifest_path).hexdigest,
                              Digest::SHA256.file(evidence_path).hexdigest],
           "manifest checks changed the manifest or evidence")
    check!(Dir.children(work).sort == ["link-root", "private", "root", "special"],
           "manifest checks created, moved or removed a work item")
  end
  puts "ok manifest"
end

if wanted?("restore_gate")
  Dir.mktmpdir("ug-inventory-restore-gate.") do |work|
    original = File.join(work, "original")
    private_dir = File.join(work, "private")
    FileUtils.mkdir_p(original)
    FileUtils.mkdir_p(private_dir)
    build_tree(original)
    large = "0123456789abcdef" * 4375
    write_file(File.join(original, "data", "large.bin"), large, 0o640)
    inactive = NOW - (10 * DAY)
    manifest = scan_root(original, inactive)
    manifest_path = File.join(private_dir, "manifest.json")
    evidence_path = File.join(private_dir, "evidence.json")
    File.binwrite(manifest_path, JSON.generate(manifest))
    evidence = base_evidence(manifest, inactive)
    File.binwrite(evidence_path, JSON.generate(evidence))
    before_original = tree_state(original)
    before_private = [Digest::SHA256.file(manifest_path).hexdigest,
                      Digest::SHA256.file(evidence_path).hexdigest]
    total = manifest["items"].select { |i| i["kind"] == "file" }.sum { |i| i["bytes"] }
    check!(total > 65_536, "the restore fixture has no multichunk file")

    restored = File.join(work, "restored")
    out, err, status = run_tool("restore", "--manifest", manifest_path, "--source", original,
                                "--target", restored, "--evidence", evidence_path,
                                "--now", NOW.to_s, "--json")
    result = parse_json!(out, "restore gate")
    check!(status.exitstatus == 0 && err.empty? && result["ok"] == true &&
           result["command"] == "restore" && result["restored"] == true &&
           result["restore_accepted"] == true && result["target_verified"] == true &&
           result["source_preserved"] == true && result["preserve"] == true &&
           result["remove"] == false && result["bytes"] == total &&
           result["items"] == manifest["items"].length &&
           result["manifest_sha256"] == manifest["manifest_sha256"] &&
           result["backup_sha256"] == BACKUP_SHA,
           "restore copy gate failed: #{out} #{err}")
    check!(tree_state(original) == before_original, "restore changed the source tree")
    check!(tree_shape(restored) == tree_shape(original), "restored shape differs from source")
    check!(tree_owners(restored) == tree_owners(original), "restored owners differ from source")
    check!(Digest::SHA256.file(File.join(restored, "data", "large.bin")).hexdigest ==
           Digest::SHA256.hexdigest(large), "restored large file differs from source")
    check!([Digest::SHA256.file(manifest_path).hexdigest,
            Digest::SHA256.file(evidence_path).hexdigest] == before_private,
           "restore changed the manifest or evidence")
    before_restored_tree = tree_state(restored)

    held = File.join(work, "original-held")
    File.rename(original, held)
    begin
      out, err, status = run_tool("verify", "--manifest", manifest_path, "--root", restored,
                                  "--evidence", evidence_path, "--now", NOW.to_s, "--json")
      verified = parse_json!(out, "source-free verify")
      check!(status.exitstatus == 0 && err.empty? && verified["ok"] == true &&
             verified["command"] == "verify",
             "verify needed the source path: #{out} #{err}")
      check!(tree_state(held) == before_original, "verify changed the held source tree")
    ensure
      File.rename(held, original)
    end
    check!(tree_state(original) == before_original,
           "source was not preserved across isolation check")

    mapped_evidence = deep_copy(evidence)
    mapped_evidence["restore"]["target_owner"] = "#{Process.uid}:#{Process.gid}"
    mapped_path = File.join(private_dir, "mapped.json")
    File.binwrite(mapped_path, JSON.generate(mapped_evidence))
    mapped = File.join(work, "mapped")
    out, err, status = run_tool("restore", "--manifest", manifest_path, "--source", original,
                                "--target", mapped, "--evidence", mapped_path,
                                "--now", NOW.to_s, "--json")
    result = parse_json!(out, "mapped restore")
    check!(status.exitstatus == 0 && err.empty? && result["ok"] == true &&
           result["target_verified"] == true && result["source_preserved"] == true,
           "mapped owner restore failed: #{out} #{err}")
    check!(tree_shape(mapped) == tree_shape(original), "mapped restore shape differs")
    check!(tree_owners(mapped).all? { |_rel, uid, gid| uid == Process.uid && gid == Process.gid },
           "mapped restore did not apply target_owner")

    if Process.uid != 0
      bad_owner = deep_copy(evidence)
      bad_owner["restore"]["target_owner"] = "#{Process.uid + 1}:#{Process.gid + 1}"
      bad_owner_path = File.join(private_dir, "bad-owner.json")
      File.binwrite(bad_owner_path, JSON.generate(bad_owner))
      blocked = File.join(work, "blocked")
      children_before = Dir.children(work).sort
      private_before = [Digest::SHA256.file(manifest_path).hexdigest,
                        Digest::SHA256.file(evidence_path).hexdigest,
                        Digest::SHA256.file(mapped_path).hexdigest,
                        Digest::SHA256.file(bad_owner_path).hexdigest]
      out, err, status = run_tool("restore", "--manifest", manifest_path, "--source", original,
                                  "--target", blocked, "--evidence", bad_owner_path,
                                  "--now", NOW.to_s, "--json")
      detail = parse_json!(out, "metadata failure restore")
      check!(status.exitstatus == 77 && err.empty? && detail["ok"] == false &&
             detail["code"] == 77 && detail["id"] == "metadata_mismatch" &&
             !out.include?(blocked),
             "failed metadata restore was not refused safely: #{out} #{err}")
      check!(!File.exist?(blocked) && !File.symlink?(blocked),
             "failed metadata restore left the target")
      check!(Dir.children(work).sort == children_before,
             "failed metadata restore left a staging folder")
      check!(tree_state(original) == before_original,
             "failed metadata restore changed the source")
      check!([Digest::SHA256.file(manifest_path).hexdigest,
              Digest::SHA256.file(evidence_path).hexdigest,
              Digest::SHA256.file(mapped_path).hexdigest,
              Digest::SHA256.file(bad_owner_path).hexdigest] == private_before,
             "failed metadata restore changed private files")
    end

    space = deep_copy(evidence)
    space["restore"]["required_bytes"] = total - 1
    space["restore"]["free_bytes"] = total
    space_path = File.join(private_dir, "space.json")
    File.binwrite(space_path, JSON.generate(space))
    no_space = File.join(work, "no-space")
    out, err, status = run_tool("restore", "--manifest", manifest_path, "--source", original,
                                "--target", no_space, "--evidence", space_path,
                                "--now", NOW.to_s, "--json")
    check_refusal!(out, err, status, 76, "free_space", "restore space",
                   "free space", "ug-inventory")
    check!(!File.exist?(no_space) && !File.symlink?(no_space),
           "space refusal created the restore target")
    out, err, status = run_tool("verify", "--manifest", manifest_path, "--root", restored,
                                "--evidence", space_path, "--now", NOW.to_s, "--json")
    check_refusal!(out, err, status, 76, "free_space", "verify space",
                   "free space", "ug-inventory")

    tight = deep_copy(evidence)
    tight["restore"]["required_bytes"] = total
    tight["restore"]["free_bytes"] = total - 1
    tight_path = File.join(private_dir, "tight.json")
    File.binwrite(tight_path, JSON.generate(tight))
    tight_target = File.join(work, "tight")
    out, err, status = run_tool("restore", "--manifest", manifest_path, "--source", original,
                                "--target", tight_target, "--evidence", tight_path,
                                "--now", NOW.to_s, "--json")
    check_refusal!(out, err, status, 76, "free_space", "tight space",
                   "free space", "ug-inventory")
    check!(!File.exist?(tight_target) && !File.symlink?(tight_target),
           "tight space refusal created the restore target")

    old_inactive = NOW - (40 * DAY)
    old_manifest = scan_root(original, old_inactive)
    old_manifest_path = File.join(private_dir, "old-manifest.json")
    File.binwrite(old_manifest_path, JSON.generate(old_manifest))
    retired = deep_copy(base_evidence(old_manifest, old_inactive))
    retired["old_account"] = "alice-old"
    retired["handovers"] = [NOW - (45 * DAY)]
    retired["switch_complete"] = true
    retired["independent_operation"] = true
    retired["unresolved_failures"] = []
    retired["backup"]["verified_at"] = NOW - (35 * DAY)
    retired["restore"]["accepted_at"] = NOW - (34 * DAY)
    retire_path = File.join(private_dir, "retire.json")
    File.binwrite(retire_path, JSON.generate(retired))

    out, err, status = run_tool("verify", "--manifest", old_manifest_path, "--root", restored,
                                "--evidence", retire_path, "--now", NOW.to_s, "--json")
    expired = parse_json!(out, "expired verify")
    check!(status.exitstatus == 0 && err.empty? && expired["ok"] == true &&
           expired["hold_active"] == false && expired["preserve"] == true,
           "expired hold verify failed: #{out} #{err}")

    before_children = Dir.children(work).sort
    before_retire_trees = [tree_state(original), tree_state(restored), tree_state(private_dir)]
    out, err, status = run_tool("retire", "--manifest", old_manifest_path, "--root", restored,
                                "--evidence", retire_path, "--now", NOW.to_s, "--json")
    check_refusal!(out, err, status, 2, "owner_approval", "retire without approval",
                   "explicit owner approval", "ug-inventory")
    check!([tree_state(original), tree_state(restored), tree_state(private_dir)] == before_retire_trees &&
           Dir.children(work).sort == before_children,
           "held retirement changed a tree or work item")

    approved = deep_copy(retired)
    approved["approval"] = {
      "action" => "remove", "account" => "alice-old",
      "sha256" => BACKUP_SHA, "approved_at" => NOW - (4 * DAY)
    }
    approved_path = File.join(private_dir, "approved.json")
    File.binwrite(approved_path, JSON.generate(approved))
    before_approved_private = tree_state(private_dir)
    out, err, status = run_tool("retire", "--manifest", old_manifest_path, "--root", restored,
                                "--evidence", approved_path, "--now", NOW.to_s, "--json")
    result = parse_json!(out, "approved retire")
    check!(status.exitstatus == 0 && err.empty? && result["ok"] == true &&
           result["state"] == "review" && result["owner_review"] == true &&
           result["remove"] == false && result["preserve"] == true &&
           result["restore_accepted"] == true && result["hold_active"] == false &&
           result["hold_until"] == old_inactive + HOLD &&
           result["manifest_sha256"] == old_manifest["manifest_sha256"] &&
           result["backup_sha256"] == BACKUP_SHA &&
           result["items"] == old_manifest["items"].length &&
           result["bytes"] == total,
           "approved retirement was not review only: #{out} #{err}")
    check!(tree_state(original) == before_original &&
           tree_state(restored) == before_restored_tree &&
           tree_state(private_dir) == before_approved_private &&
           Dir.children(work).sort == before_children,
           "approved retirement changed a tree, work item or evidence file")

    boundary_inactive = NOW - HOLD
    boundary_manifest = scan_root(original, boundary_inactive)
    boundary_manifest_path = File.join(private_dir, "boundary-manifest.json")
    File.binwrite(boundary_manifest_path, JSON.generate(boundary_manifest))
    boundary = deep_copy(base_evidence(boundary_manifest, boundary_inactive))
    boundary["old_account"] = "alice-old"
    boundary["handovers"] = [NOW - HOLD]
    boundary["switch_complete"] = true
    boundary["independent_operation"] = true
    boundary["unresolved_failures"] = []
    boundary["backup"]["verified_at"] = NOW - (20 * DAY)
    boundary["restore"]["accepted_at"] = NOW - (15 * DAY)
    boundary["approval"] = {
      "action" => "remove", "account" => "alice-old",
      "sha256" => BACKUP_SHA, "approved_at" => NOW
    }
    boundary_path = File.join(private_dir, "boundary.json")
    File.binwrite(boundary_path, JSON.generate(boundary))
    before_boundary_private = tree_state(private_dir)
    out, err, status = run_tool("retire", "--manifest", boundary_manifest_path, "--root", restored,
                                "--evidence", boundary_path, "--now", NOW.to_s, "--json")
    result = parse_json!(out, "boundary retire")
    check!(status.exitstatus == 0 && err.empty? && result["ok"] == true &&
           result["state"] == "review" && result["remove"] == false &&
           result["hold_until"] == NOW && result["hold_active"] == false,
           "exact hold boundary was not review only: #{out} #{err}")
    check!(tree_state(original) == before_original &&
           tree_state(restored) == before_restored_tree &&
           tree_state(private_dir) == before_boundary_private,
           "boundary retirement changed a tree or evidence file")
    check!(Dir.children(work).sort == ["mapped", "original", "private", "restored"],
           "restore gate created, moved or removed a work item")
  end
  puts "ok restore_gate"
end

if wanted?("evidence_gate")
  Dir.mktmpdir("ug-evidence-gate.") do |work|
    baseline = sample_baseline
    review = sample_review
    baseline_path = File.join(work, "baseline.json")
    review_path = File.join(work, "review.json")
    File.binwrite(baseline_path, JSON.generate(baseline))
    File.binwrite(review_path, JSON.generate(review))
    before_files = [Digest::SHA256.file(baseline_path).hexdigest,
                    Digest::SHA256.file(review_path).hexdigest]

    out, err, status = run_evidence_stdin(["baseline", "--json"], JSON.generate(baseline))
    result = parse_json!(out, "stdin baseline")
    check!(status.exitstatus == 0 && err.empty? && result["ok"] == true &&
           result["command"] == "baseline" && result["planned"] == 2 &&
           result["passed"] == 2 && result["breaks_caught"] == 2,
           "baseline from stdin failed: #{out} #{err}")

    d = deep_copy(baseline)
    d["records"][0]["exit"] = 70
    evidence_refusal_case!(work, "baseline", d, "base-crashed", 70, "crashed_test", "crashed test")
    d = deep_copy(baseline)
    d["records"][0]["exit"] = 66
    evidence_refusal_case!(work, "baseline", d, "base-skipped", 66, "skipped_case",
                           "skipped required case")
    d = deep_copy(baseline)
    d["records"][0]["observed"] = false
    evidence_refusal_case!(work, "baseline", d, "base-unobserved", 1, "baseline_failed",
                           "baseline failed")
    d = deep_copy(baseline)
    d["records"].delete_at(3)
    evidence_refusal_case!(work, "baseline", d, "base-missing", 66, "incomplete_results",
                           "evidence gap or replay")
    d = deep_copy(baseline)
    d["records"] << deep_copy(d["records"][0])
    evidence_refusal_case!(work, "baseline", d, "base-repeat", 66, "incomplete_results",
                           "evidence gap or replay")
    d = deep_copy(baseline)
    d["breaks"].delete("1.2")
    evidence_refusal_case!(work, "baseline", d, "base-no-break", 66, "missing_isolated_break",
                           "missing isolated break")
    d = deep_copy(baseline)
    d["breaks"]["1.2"] = ""
    evidence_refusal_case!(work, "baseline", d, "base-empty-break", 66, "missing_isolated_break",
                           "missing isolated break")
    d = deep_copy(baseline)
    d["breaks"] = {
      "1.1" => {"description" => "break for case 1.1", "effect" => "shared value fails"},
      "1.2" => {"description" => "break for case 1.2", "effect" => "shared value fails"}
    }
    evidence_refusal_case!(work, "baseline", d, "base-shared-effect", 66, "break_not_isolated",
                           "break not isolated")
    d = deep_copy(baseline)
    d["breaks"] = {
      "1.1" => {"description" => "break for case 1.1", "effect" => "changes case 1.2"},
      "1.2" => {"description" => "break for case 1.2", "effect" => "case 1.2 fails alone"}
    }
    evidence_refusal_case!(work, "baseline", d, "base-cross-case-effect", 66, "break_not_isolated",
                           "break not isolated")
    d = deep_copy(baseline)
    d["breaks"] = {
      "1.1" => {"description" => "break for case 1.1", "effect" => "case 1.1 fails"},
      "1.2" => {"description" => "break for case 1.2", "effect" => "case 1.2 fails"}
    }
    out, err, status = run_evidence_stdin(["baseline", "--json"], JSON.generate(d))
    result = parse_json!(out, "object break baseline")
    check!(status.exitstatus == 0 && err.empty? && result["ok"] == true &&
           result["command"] == "baseline" && result["breaks_caught"] == 2,
           "isolated break effects were not accepted: #{out} #{err}")
    d = deep_copy(baseline)
    d["format"] = 2
    evidence_refusal_case!(work, "baseline", d, "base-format", 78, "invalid_evidence",
                           "not valid evidence")
    d = deep_copy(baseline)
    d["records"][3]["exit"] = 70
    evidence_refusal_case!(work, "baseline", d, "break-crashed", 70, "crashed_test",
                           "crashed test")
    d = deep_copy(baseline)
    d["records"][3]["exit"] = 66
    evidence_refusal_case!(work, "baseline", d, "break-skipped", 66, "skipped_case",
                           "skipped required case")
    d = deep_copy(baseline)
    d["records"][3]["exit"] = 0
    evidence_refusal_case!(work, "baseline", d, "break-passed", 65, "escaped_break",
                           "still passes with the break")
    d = deep_copy(baseline)
    d["records"][3]["observed"] = false
    evidence_refusal_case!(work, "baseline", d, "break-unobserved", 65, "escaped_break",
                           "still passes with the break")

    out, err, status = run_evidence_stdin(["baseline", "--json"], "{bad")
    check_refusal!(out, err, status, 78, "invalid_evidence", "bad stdin",
                   "not valid evidence", "ug-evidence")
    out, err, status = run_evidence_stdin(["baseline"], "{bad")
    check!(status.exitstatus == 78 && out.empty? &&
           err.include?("ug-evidence: not valid evidence"),
           "plain malformed stdin error is wrong: #{out.inspect} #{err.inspect}")
    duplicate_raw = JSON.generate(baseline).sub('"format":1', '"format":1,"format":1')
    duplicate_path = File.join(work, "duplicate.json")
    File.binwrite(duplicate_path, duplicate_raw)
    out, err, status = run_evidence("baseline", "--file", duplicate_path, "--json")
    check_refusal!(out, err, status, 78, "invalid_evidence", "duplicate keys",
                   "not valid evidence", "ug-evidence")
    symlink_path = File.join(work, "baseline-link.json")
    File.symlink(baseline_path, symlink_path)
    out, err, status = run_evidence("baseline", "--file", symlink_path, "--json")
    check_refusal!(out, err, status, 78, "invalid_evidence", "symlink evidence",
                   "not valid evidence", "ug-evidence")
    check!(File.symlink?(symlink_path) &&
           Digest::SHA256.file(baseline_path).hexdigest == before_files[0],
           "refused symlink evidence changed files")
    oversized_path = File.join(work, "oversized.json")
    File.open(oversized_path, "wb") { |file| file.truncate((8 * 1024 * 1024) + 1) }
    out, err, status = run_evidence("baseline", "--file", oversized_path, "--json")
    check_refusal!(out, err, status, 78, "invalid_evidence", "oversized evidence",
                   "not valid evidence", "ug-evidence")
    check!(File.size(oversized_path) == (8 * 1024 * 1024) + 1,
           "refused oversized evidence changed its size")
    missing_path = File.join(work, "missing.json")
    out, err, status = run_evidence("baseline", "--file", missing_path, "--json")
    check_refusal!(out, err, status, 78, "invalid_evidence", "missing evidence",
                   "not valid evidence", "ug-evidence")
    out, err, status = run_evidence
    check!(status.exitstatus == 64 && out.empty? && err.include?("ug-evidence: usage:"),
           "no-argument usage error is wrong: #{out.inspect} #{err.inspect}")
    out, err, status = run_evidence("baseline", "--head", "rev-1", "--json")
    check_refusal!(out, err, status, 64, "usage", "baseline head option", nil, "ug-evidence")
    out, err, status = run_evidence("review", "--bogus", "--json")
    check_refusal!(out, err, status, 64, "usage", "unknown option", nil, "ug-evidence")

    out, err, status = run_evidence("review", "--file", review_path, "--json")
    result = parse_json!(out, "review without pins")
    check!(status.exitstatus == 0 && err.empty? && result["ok"] == true &&
           result["command"] == "review" && result["revision"] == "rev-1" &&
           result["digest"] == "c" * 64 && result["attempt"] == 2 &&
           result["cleanup"] == "completed",
           "valid review without pins failed: #{out} #{err}")

    review2 = deep_copy(review)
    review2["build"] = {
      "revision" => "rev-2", "digest" => "f" * 64,
      "environment" => "linux-x86_64 bash 3.2", "inputs_digest" => "a" * 64
    }
    review2["proof"]["revision"] = "rev-2"
    review2["proof"]["digest"] = "f" * 64
    review2["proof"]["environment"] = "linux-x86_64 bash 3.2"
    review2_path = File.join(work, "review2.json")
    File.binwrite(review2_path, JSON.generate(review2))
    before_files << Digest::SHA256.file(review2_path).hexdigest
    out, err, status = run_evidence("review", "--file", review2_path, "--head", "rev-2",
                                    "--build-digest", "f" * 64, "--json")
    result = parse_json!(out, "second build review")
    check!(status.exitstatus == 0 && err.empty? && result["ok"] == true &&
           result["revision"] == "rev-2" && result["digest"] == "f" * 64 &&
           result["environment"] == "linux-x86_64 bash 3.2",
           "second build was not accepted separately: #{out} #{err}")
    out, err, status = run_evidence("review", "--file", review2_path, "--head", "rev-2",
                                    "--build-digest", "c" * 64, "--json")
    check_refusal!(out, err, status, 76, "another_build", "cross build digest",
                   "another build", "ug-evidence")
    out, err, status = run_evidence("review", "--file", review2_path, "--head", "rev-1",
                                    "--build-digest", "f" * 64, "--json")
    check_refusal!(out, err, status, 76, "another_revision", "cross build revision",
                   "another revision", "ug-evidence")

    d = deep_copy(review)
    d["proof"]["leak_free"] = false
    evidence_refusal_case!(work, "review", d, "review-leak", 76, "evidence_leak",
                           "evidence not leak free")
    d = deep_copy(review)
    d["proof"]["cleanup"] = "pending"
    evidence_refusal_case!(work, "review", d, "review-cleanup", 76, "missing_outcome",
                           "missing outcome field")
    d = deep_copy(review)
    d["proof"]["action"] = ""
    evidence_refusal_case!(work, "review", d, "review-empty-action", 76, "missing_outcome",
                           "missing outcome field")
    d = deep_copy(review)
    d["proof"]["cause"] = 42
    evidence_refusal_case!(work, "review", d, "review-cause-type", 78, "invalid_evidence",
                           "not valid evidence")
    d = deep_copy(review)
    d["proof"]["token"] = "synthetic"
    evidence_refusal_case!(work, "review", d, "review-extra-proof", 78, "invalid_evidence",
                           "not valid evidence")
    d = deep_copy(review)
    d["proof"]["environment"] = "another-os"
    evidence_refusal_case!(work, "review", d, "review-environment", 76, "another_build",
                           "another build")
    d = deep_copy(review)
    d["proof"]["digest"] = "e" * 64
    evidence_refusal_case!(work, "review", d, "review-digest", 76, "another_build",
                           "another build")
    d = deep_copy(review)
    d["proof"]["revision"] = "rev-0"
    evidence_refusal_case!(work, "review", d, "review-revision", 76, "another_revision",
                           "another revision")
    d = deep_copy(review)
    d["attempts"] = [{"attempt" => 1, "exit" => 1}, {"attempt" => 1, "exit" => 0}]
    evidence_refusal_case!(work, "review", d, "review-duplicate-attempt", 76, "missing_attempt",
                           "failed attempt missing")
    d = deep_copy(review)
    d["proof"]["attempt"] = 1
    d["attempts"] = [{"attempt" => 1, "exit" => 0}, {"attempt" => 2, "exit" => 1}]
    evidence_refusal_case!(work, "review", d, "review-high-attempt", 76, "stale_attempt",
                           "stale attempt")
    d = deep_copy(review)
    d["attempts"] = [{"attempt" => 1, "exit" => 1}, {"attempt" => 2, "exit" => 1}]
    evidence_refusal_case!(work, "review", d, "review-attempt-exit", 76, "stale_attempt",
                           "stale attempt")
    d = deep_copy(review)
    d["attempts"] = []
    evidence_refusal_case!(work, "review", d, "review-empty-attempts", 78, "invalid_evidence",
                           "not valid evidence")
    d = deep_copy(review)
    d["proof"]["attempt"] = 0
    evidence_refusal_case!(work, "review", d, "review-zero-attempt", 78, "invalid_evidence",
                           "not valid evidence")
    d = deep_copy(review)
    d["reviewer"] = ""
    evidence_refusal_case!(work, "review", d, "review-no-reviewer", 78, "invalid_evidence",
                           "not valid evidence")
    d = deep_copy(review)
    d["build"]["digest"] = "C" * 64
    evidence_refusal_case!(work, "review", d, "review-build-shape", 78, "invalid_evidence",
                           "not valid evidence")
    d = deep_copy(review)
    d["format"] = 2
    evidence_refusal_case!(work, "review", d, "review-format", 78, "invalid_evidence",
                           "not valid evidence")
    d = deep_copy(review)
    d["proof"]["receiver_effect"] = 0
    evidence_refusal_case!(work, "review", d, "review-zero-effect", 76, "side_effect_mismatch",
                           "side effect mismatch")
    d = deep_copy(review)
    d["proof"]["receiver_effect"] = 2
    evidence_refusal_case!(work, "review", d, "review-duplicate-effect", 76,
                           "side_effect_mismatch", "side effect mismatch")
    d = deep_copy(review)
    d["proof"].delete("receiver_effect")
    evidence_refusal_case!(work, "review", d, "review-no-effect", 76, "side_effect_mismatch",
                           "side effect mismatch")
    d = deep_copy(review)
    d["proof"]["receiver_fresh"] = false
    evidence_refusal_case!(work, "review", d, "review-stale-effect", 76, "side_effect_mismatch",
                           "side effect mismatch")
    d = deep_copy(review)
    d["proof"].delete("diff_digest")
    evidence_refusal_case!(work, "review", d, "review-no-diff-digest", 76, "diff_comparison",
                           "diff comparison")
    d = deep_copy(review)
    d["proof"]["diff_digest"] = "nothex"
    evidence_refusal_case!(work, "review", d, "review-bad-diff-digest", 76, "diff_comparison",
                           "diff comparison")

    build1 = deep_copy(review["build"])
    build2 = {
      "revision" => "rev-2", "digest" => "f" * 64,
      "environment" => "linux-x86_64 bash 3.2", "inputs_digest" => "a" * 64
    }
    make_record = lambda do |build, harness|
      proof = deep_copy(review["proof"])
      proof["revision"] = build["revision"]
      proof["digest"] = build["digest"]
      proof["environment"] = build["environment"]
      proof["attempt"] = 1
      proof["harness"] = harness
      proof["caught"] = true
      {"proof" => proof, "attempts" => [{"attempt" => 1, "exit" => 0}],
       "reviewer" => "independent reviewer"}
    end
    make_build = lambda do |build|
      proofs = {}
      %w[terminal omp opencode hermes].each { |harness| proofs[harness] = make_record.call(build, harness) }
      {"build" => build, "proofs" => proofs}
    end
    matrix = {"format" => 1, "builds" => [build1, build2].map { |build| make_build.call(build) }}
    matrix_path = File.join(work, "matrix.json")
    File.binwrite(matrix_path, JSON.generate(matrix))
    before_files << Digest::SHA256.file(matrix_path).hexdigest
    out, err, status = run_evidence("matrix", "--file", matrix_path, "--json")
    result = parse_json!(out, "matrix")
    check!(status.exitstatus == 0 && err.empty? && result["ok"] == true &&
           result["command"] == "matrix" && result["builds"] == 2 &&
           result["harnesses"] == 4 && result["proofs"] == 8,
           "valid build matrix was not accepted: #{out} #{err}")
    check!(Digest::SHA256.file(matrix_path).hexdigest == before_files.last,
           "matrix changed its evidence file")

    d = deep_copy(matrix)
    d["builds"][0]["proofs"].delete("opencode")
    d["builds"][0]["proofs"]["hermes"]["proof"]["exit"] = 70
    evidence_refusal_case!(work, "matrix", d, "matrix-missing", 66, "missing_harness_evidence",
                           "missing harness evidence")
    d = deep_copy(matrix)
    d["builds"][1]["proofs"]["terminal"]["proof"]["digest"] = "c" * 64
    evidence_refusal_case!(work, "matrix", d, "matrix-cross-build", 76, "another_build",
                           "another build")
    d = deep_copy(matrix)
    d["builds"][1]["proofs"]["terminal"]["proof"]["caught"] = false
    evidence_refusal_case!(work, "matrix", d, "matrix-escaped", 65, "escaped_break",
                           "still passes with the break")
    d = deep_copy(matrix)
    d["builds"].append(deep_copy(d["builds"][0]))
    evidence_refusal_case!(work, "matrix", d, "matrix-replay", 66, "evidence_gap_or_replay",
                           "evidence gap or replay")

    raw = deep_copy(review)
    raw["proof"]["cause"] = "failed case printed ghp_abcdefghijklmnopqrstuvwxyz at /private/synthetic/case.log"
    raw["proof"]["effect"] = "receiver saw /private/synthetic/effect"
    raw_path = File.join(work, "raw-leak.json")
    File.binwrite(raw_path, JSON.generate(raw))
    before_raw = Digest::SHA256.file(raw_path).hexdigest
    out, err, status = run_evidence("review", "--file", raw_path, "--head", "rev-1",
                                    "--build-digest", "c" * 64, "--json")
    check_refusal!(out, err, status, 76, "evidence_leak", "raw leak refusal",
                   "evidence not leak free", "ug-evidence")
    out, err, status = run_evidence("redact", "--file", raw_path, "--json")
    check!(status.exitstatus == 0 && err.empty?, "redaction failed: #{out} #{err}")
    redacted = parse_json!(out, "redacted evidence")
    check!(!out.include?("ghp_") && !out.include?("/private/synthetic"),
           "redacted output still holds a secret or private path")
    check!(redacted["format"] == 1 && redacted["proof"].is_a?(Hash) &&
           %w[cause action effect observer cleanup].all? { |field|
             redacted["proof"][field].is_a?(String) && !redacted["proof"][field].strip.empty?
           } &&
           redacted["proof"]["cleanup"] == "completed",
           "redaction dropped an outcome field")
    saved_path = File.join(work, "saved-redacted.json")
    File.binwrite(saved_path, out)
    saved_text = File.read(saved_path)
    check!(!saved_text.include?("ghp_") && !saved_text.include?("/private/synthetic"),
           "saved redacted evidence still holds a secret or private path")
    out, err, status = run_evidence("review", "--file", saved_path, "--head", "rev-1",
                                    "--build-digest", "c" * 64, "--json")
    result = parse_json!(out, "review redacted")
    check!(status.exitstatus == 0 && err.empty? && result["ok"] == true,
           "redacted evidence was not accepted: #{out} #{err}")
    out_path = File.join(work, "written-redacted.json")
    out, err, status = run_evidence("redact", "--file", raw_path, "--out", out_path, "--json")
    result = parse_json!(out, "redact out")
    check!(status.exitstatus == 0 && err.empty? && result["ok"] == true &&
           result["command"] == "redact" && result["redacted"] == true &&
           !File.read(out_path).include?("ghp_") &&
           !File.read(out_path).include?("/private/synthetic"),
           "redaction to a file was not safe: #{out} #{err}")
    check!(Digest::SHA256.file(raw_path).hexdigest == before_raw,
           "redaction changed its input evidence")

    check!(Digest::SHA256.file(baseline_path).hexdigest == before_files[0] &&
           Digest::SHA256.file(review_path).hexdigest == before_files[1] &&
           Digest::SHA256.file(review2_path).hexdigest == before_files[2] &&
           Digest::SHA256.file(matrix_path).hexdigest == before_files[3],
           "evidence gate refusals changed an evidence file")

    Dir.mktmpdir("ug-run-gate.") do |gate|
      %w[tests/breaks host/lib host/agent].each { |dir| FileUtils.mkdir_p(File.join(gate, dir)) }
      %w[tests/run tests/lib.bash host/lib/exit-codes host/lib/exit.bash host/agent/secret-pattern].each do |rel|
        FileUtils.cp(File.join(ROOT, rel), File.join(gate, rel))
      end
      run_gate = lambda do |*ids|
        Dir.chdir(gate) { Open3.capture3({"HOME" => gate}, "/bin/bash", "tests/run", *ids) }
      end
      small = File.join(gate, "tests", "small.bash")
      File.binwrite(small, "t_1_1() {\n  fail 'the value is bad'\n}\n")
      out, err, status = run_gate.call("1.1")
      check!(status.exitstatus == 1 && err.empty? &&
             out.include?("ASSERT-FAILED 1.1: the value is bad"),
             "tests/run did not report a failed assertion: #{out.inspect} #{err.inspect}")
      File.binwrite(small, "t_1_1() {\n  exit 9\n}\n")
      out, err, status = run_gate.call("1.1")
      check!(status.exitstatus == 70 && out.empty? && err.include?("run: 1.1 exited 9"),
             "tests/run did not report a crashed test: #{out.inspect} #{err.inspect}")
      out, err, status = run_gate.call("9.9")
      check!(status.exitstatus == 64 && out.empty? && err.include?("no test 9.9"),
             "tests/run did not refuse a missing test id: #{out.inspect} #{err.inspect}")
      File.binwrite(small, "t_1_1() {\n  :\n}\n")
      out, err, status = run_gate.call("1.1")
      check!(status.exitstatus == 0 && err.empty? && out == "ok 1.1\n",
             "tests/run did not report a passing test: #{out.inspect} #{err.inspect}")
      File.binwrite(File.join(gate, "tests", "dup.bash"), "t_1_1() {\n  :\n}\n")
      out, err, status = run_gate.call("1.1")
      check!(status.exitstatus == 70 && out.empty? && err.include?("duplicate test ids: 1.1"),
             "tests/run did not refuse a duplicate test id: #{out.inspect} #{err.inspect}")
    end
  end
  puts "ok evidence_gate"
end

if wanted?("space")
  Dir.mktmpdir("ug-inventory-space.") do |work|
    old = File.join(work, "old")
    snapshot = File.join(work, "snapshot")
    FileUtils.mkdir_p(old)
    FileUtils.mkdir_p(snapshot)
    shared = "shared-block\n"
    old_only = "old-only\n"
    snapshot_only = "snapshot-only\n"
    write_file(File.join(old, "shared.bin"), shared, 0o600)
    write_file(File.join(old, "old.bin"), old_only, 0o600)
    File.link(File.join(old, "shared.bin"), File.join(snapshot, "shared-copy.bin"))
    write_file(File.join(snapshot, "new.bin"), snapshot_only, 0o600)
    before = [tree_state(old), tree_state(snapshot)]
    out, err, status = run_tool("space", "--old", old, "--snapshot", snapshot, "--json")
    result = parse_json!(out, "space")
    expected_combined = shared.bytesize + old_only.bytesize + snapshot_only.bytesize
    check!(status.exitstatus == 0 && err.empty? && result["ok"] == true &&
           result["command"] == "space" && result["counted_once"] == true &&
           result["preserve"] == true && result["remove"] == false,
           "space comparison failed: #{out} #{err}")
    check!(result["old_logical_bytes"] == shared.bytesize + old_only.bytesize &&
           result["snapshot_logical_bytes"] == shared.bytesize + snapshot_only.bytesize &&
           result["logical_bytes"] == (2 * shared.bytesize) + old_only.bytesize + snapshot_only.bytesize &&
           result["shared_bytes"] == shared.bytesize &&
           result["old_only_bytes"] == old_only.bytesize &&
           result["snapshot_only_bytes"] == snapshot_only.bytesize &&
           result["additional_bytes"] == snapshot_only.bytesize &&
           result["recoverable_bytes"] == old_only.bytesize &&
           result["combined_bytes"] == expected_combined &&
           result["combined_bytes"] < result["logical_bytes"] &&
           result["shared_blocks"] == 1,
           "space comparison did not count shared blocks once: #{out}")
    check!(result["recoverable_bytes"] < old_only.bytesize + shared.bytesize,
           "shared blocks were counted as reclaimable space after release: #{out}")
    check!([tree_state(old), tree_state(snapshot)] == before,
           "space comparison changed a tree")
    missing = File.join(work, "missing")
    out, err, status = run_tool("space", "--old", old, "--snapshot", missing, "--json")
    check_refusal!(out, err, status, 76, "incomplete", "missing space root",
                   "incomplete inventory", "ug-inventory")
    check!(!out.include?(missing), "space refusal leaked a path")
  end
  puts "ok space"
end

if wanted?("snapshot")
  Dir.mktmpdir("ug-inventory-snapshot.") do |work|
    previous = File.join(work, "previous")
    source = File.join(work, "source")
    FileUtils.mkdir_p(previous)
    FileUtils.mkdir_p(source)
    shared = "unchanged-block\n"
    write_file(File.join(previous, "shared.bin"), shared, 0o600)
    write_file(File.join(previous, "changed.bin"), "old-changed-block\n", 0o600)
    File.link(File.join(previous, "shared.bin"), File.join(source, "shared.bin"))
    write_file(File.join(source, "changed.bin"), "new-changed-block\n", 0o600)
    fresh = "fresh-snapshot-data\n" * 100
    write_file(File.join(source, "fresh.bin"), fresh, 0o640)
    before = [tree_state(previous), tree_state(source)]
    before_children = Dir.children(work).sort
    target = File.join(work, "snapshot-new")
    out, err, status = run_tool("snapshot", "--source", source, "--previous", previous,
                                "--target", target, "--free-bytes", (fresh.bytesize - 1).to_s,
                                "--now", NOW.to_s, "--json")
    detail = parse_json!(out, "tight snapshot")
    check!(status.exitstatus == 76 && err.empty? && detail["ok"] == false &&
           detail["code"] == 76 && detail["id"] == "free_space" &&
           detail["text"] == "free space",
           "snapshot free-space preflight was not refused: #{out} #{err}")
    check!(!File.exist?(target) && !File.symlink?(target) &&
           Dir.children(work).sort == before_children,
           "refused snapshot left a partial snapshot or staging folder")
    check!([tree_state(previous), tree_state(source)] == before,
           "refused snapshot changed a tree")
    additional = "new-changed-block\n".bytesize + fresh.bytesize
    free = additional + 1
    out, err, status = run_tool("snapshot", "--source", source, "--previous", previous,
                                "--target", target, "--free-bytes", free.to_s,
                                "--now", NOW.to_s, "--json")
    result = parse_json!(out, "snapshot")
    check!(status.exitstatus == 0 && err.empty? && result["ok"] == true &&
           result["command"] == "snapshot" && result["snapshot_created"] == true &&
           result["target_verified"] == true && result["previous_preserved"] == true &&
           result["preserve"] == true && result["remove"] == false &&
           result["shared_bytes"] == shared.bytesize &&
           result["additional_bytes"] == additional &&
           result["free_bytes"] == free,
           "snapshot preflight/copy failed: #{out} #{err}")
    check!(Dir.exist?(target) && tree_shape(target) == tree_shape(source),
           "snapshot copy differs from source")
    check!([tree_state(previous), tree_state(source)] == before,
           "snapshot copy changed the source or previous snapshot")
    check!(Dir.children(work).sort == (before_children + ["snapshot-new"]).sort,
           "snapshot created unexpected work items")
  end
  puts "ok snapshot"
end

if wanted?("compact_blocked")
  Dir.mktmpdir("ug-inventory-compact-blocked.") do |work|
    original = File.join(work, "original")
    private_dir = File.join(work, "private")
    FileUtils.mkdir_p(original)
    FileUtils.mkdir_p(private_dir)
    build_tree(original)
    inactive = NOW - (10 * DAY)
    manifest = scan_root(original, inactive)
    manifest_path = File.join(private_dir, "manifest.json")
    evidence_path = File.join(private_dir, "evidence.json")
    File.binwrite(manifest_path, JSON.generate(manifest))
    evidence = base_evidence(manifest, inactive)
    evidence["restore"]["sha256"] = "a" * 64
    File.binwrite(evidence_path, JSON.generate(evidence))
    before_original = tree_state(original)
    before_private = [Digest::SHA256.file(manifest_path).hexdigest,
                      Digest::SHA256.file(evidence_path).hexdigest]
    before_children = Dir.children(work).sort
    target = File.join(work, "compact.tar.gz")
    out, err, status = run_tool("compact", "--manifest", manifest_path, "--evidence", evidence_path,
                                "--source", original, "--target", target, "--now", NOW.to_s, "--json")
    check_refusal!(out, err, status, 76, "restore_not_accepted", "compact before restore",
                   "restore not accepted", "ug-inventory")
    check!(!File.exist?(target) && !File.symlink?(target) &&
           Dir.children(work).sort == before_children,
           "refused compact copy created a file or work item")
    check!(tree_state(original) == before_original &&
           [Digest::SHA256.file(manifest_path).hexdigest,
            Digest::SHA256.file(evidence_path).hexdigest] == before_private,
           "refused compact copy changed source or evidence")
  end
  puts "ok compact_blocked"
end

if wanted?("compact_after")
  Dir.mktmpdir("ug-inventory-compact.") do |work|
    original = File.join(work, "original")
    private_dir = File.join(work, "private")
    FileUtils.mkdir_p(original)
    FileUtils.mkdir_p(private_dir)
    build_tree(original)
    large = "compact-recovery-block\n" * 2000
    write_file(File.join(original, "data", "recovery.txt"), large, 0o640)
    inactive = NOW - (10 * DAY)
    manifest = scan_root(original, inactive)
    manifest_path = File.join(private_dir, "manifest.json")
    evidence_path = File.join(private_dir, "evidence.json")
    File.binwrite(manifest_path, JSON.generate(manifest))
    File.binwrite(evidence_path, JSON.generate(base_evidence(manifest, inactive)))
    before_original = tree_state(original)
    before_private = [Digest::SHA256.file(manifest_path).hexdigest,
                      Digest::SHA256.file(evidence_path).hexdigest]
    total = manifest["items"].select { |item| item["kind"] == "file" }.sum { |item| item["bytes"] }
    target = File.join(work, "compact.tar.gz")
    out, err, status = run_tool("compact", "--manifest", manifest_path, "--evidence", evidence_path,
                                "--source", original, "--target", target, "--now", NOW.to_s, "--json")
    result = parse_json!(out, "compact after")
    check!(status.exitstatus == 0 && err.empty? && result["ok"] == true &&
           result["command"] == "compact" && result["compact_created"] == true &&
           result["compact_copy"] == true && result["compact_accepted"] == false &&
           result["independent_restore_required"] == true &&
           result["replace_original"] == false && result["approval_required"] == true &&
           result["original_preserved"] == true && result["preserve"] == true &&
           result["remove"] == false && result["removed"] == false &&
           result["hold_active"] == true && result["hold_until"] == manifest["hold_until"] &&
           result["archive_bytes"] == File.size(target) &&
           result["archive_sha256"] == Digest::SHA256.file(target).hexdigest &&
           result["archive_bytes"] > 0 && result["archive_bytes"] < total,
           "compact recovery copy result is wrong: #{out} #{err}")
    check!(File.file?(target) && !File.symlink?(target),
           "compact copy is not a plain archive file")
    check!(tree_state(original) == before_original,
           "compact copy changed or removed the original")
    check!([Digest::SHA256.file(manifest_path).hexdigest,
            Digest::SHA256.file(evidence_path).hexdigest] == before_private,
           "compact copy changed the manifest or evidence")
    check!(Dir.children(work).sort == ["compact.tar.gz", "original", "private"],
           "compact copy left unexpected work items")
  end
  puts "ok compact_after"
end

if wanted?("reauthorization")
  Dir.mktmpdir("ug-inventory-reauth.") do |work|
    original = File.join(work, "original")
    restored = File.join(work, "restored")
    archive_restored = File.join(work, "archive-restored")
    private_dir = File.join(work, "private")
    old_account = File.join(work, "old-account")
    FileUtils.mkdir_p(original)
    FileUtils.mkdir_p(private_dir)
    FileUtils.mkdir_p(old_account)
    build_tree(original)
    write_file(File.join(old_account, "metadata.json"), "{\"account\":\"alice-old\"}\n", 0o600)
    before_old = tree_state(old_account)
    inactive = NOW - (10 * DAY)
    manifest = scan_root(original, inactive)
    manifest_path = File.join(private_dir, "manifest.json")
    evidence_path = File.join(private_dir, "evidence.json")
    File.binwrite(manifest_path, JSON.generate(manifest))
    evidence = base_evidence(manifest, inactive)
    evidence["restore"]["reauthorization"] = {
      "credential_references" => ["ssh:github", "keychain:tern"],
      "credential_values_copied" => false,
      "session_copied" => false,
      "old_account_preserved" => true
    }
    File.binwrite(evidence_path, JSON.generate(evidence))
    before_original = tree_state(original)
    before_private = [Digest::SHA256.file(manifest_path).hexdigest,
                      Digest::SHA256.file(evidence_path).hexdigest]
    out, err, status = run_tool("restore", "--manifest", manifest_path, "--evidence", evidence_path,
                                "--source", original, "--target", restored, "--now", NOW.to_s, "--json")
    result = parse_json!(out, "account restore")
    check!(status.exitstatus == 0 && err.empty? && result["ok"] == true &&
           result["command"] == "restore" && result["restored"] == true &&
           result["account_restore"] == true && result["archive_restore"] == false &&
           result["source_kind"] == "account" &&
           result["reauthorization_required"] == true &&
           result["credential_references"] == 2 &&
           result["credential_values_copied"] == false &&
           result["session_copied"] == false &&
           result["old_account_preserved"] == true,
           "restored account did not require reauthorization: #{out} #{err}")
    check!(tree_shape(restored) == tree_shape(original) &&
           tree_owners(restored) == tree_owners(original),
           "account restore content differs from the source")
    check!(tree_state(original) == before_original &&
           tree_state(old_account) == before_old,
           "account restore changed the source or old account metadata")

    archive_path = File.join(work, "compact.tar.gz")
    out, err, status = run_tool("compact", "--manifest", manifest_path, "--evidence", evidence_path,
                                "--source", original, "--target", archive_path, "--now", NOW.to_s, "--json")
    compact = parse_json!(out, "compact archive")
    check!(status.exitstatus == 0 && err.empty? && compact["ok"] == true &&
           compact["reauthorization_required"] == true &&
           compact["credential_references"] == 2,
           "compact archive for restore failed: #{out} #{err}")
    held = File.join(work, "original-held")
    File.rename(original, held)
    begin
      out, err, status = run_tool("restore", "--manifest", manifest_path, "--evidence", evidence_path,
                                  "--archive", archive_path, "--target", archive_restored,
                                  "--now", NOW.to_s, "--json")
      result = parse_json!(out, "archive restore")
      check!(status.exitstatus == 0 && err.empty? && result["ok"] == true &&
             result["command"] == "restore" && result["restored"] == true &&
             result["account_restore"] == true && result["archive_restore"] == true &&
             result["source_kind"] == "archive" &&
             result["reauthorization_required"] == true &&
             result["credential_references"] == 2 &&
             result["credential_values_copied"] == false &&
             result["session_copied"] == false &&
             result["old_account_preserved"] == true,
             "archive restore without original failed: #{out} #{err}")
      check!(tree_shape(archive_restored) == tree_shape(held) &&
             tree_owners(archive_restored) == tree_owners(held),
             "archive restore content differs from the source")
    ensure
      File.rename(held, original)
    end
    check!(tree_state(original) == before_original &&
           tree_state(old_account) == before_old,
           "archive restore changed the source or old account metadata")

    bad_changes = {
      "credential_values_copied" => true,
      "session_copied" => true,
      "old_account_preserved" => false
    }
    bad_changes.each do |field, value|
      bad = deep_copy(evidence)
      bad["restore"]["reauthorization"][field] = value
      bad_path = File.join(private_dir, "bad-#{field}.json")
      File.binwrite(bad_path, JSON.generate(bad))
      blocked = File.join(work, "blocked-#{field}")
      out, err, status = run_tool("restore", "--manifest", manifest_path, "--evidence", bad_path,
                                  "--source", original, "--target", blocked,
                                  "--now", NOW.to_s, "--json")
      check_refusal!(out, err, status, 76, "unsafe_restore", "bad #{field}",
                     "unsafe restore", "ug-inventory")
      check!(!File.exist?(blocked) && !File.symlink?(blocked),
             "refused reauthorization restore created a target")
    end
    check!(tree_state(original) == before_original &&
           tree_state(old_account) == before_old,
           "refused reauthorization restore changed the source or old account")

    observe = host_inventory
    observe["backup"] = evidence["backup"]
    observe["restore"] = evidence["restore"]
    out, err, status = run_retire("restore", observe)
    check!(status.exitstatus == 0 && err.empty? && out == "restore: passed\n",
           "observer rejected valid reauthorization evidence: #{out.inspect} #{err.inspect}")
    observe_bad = deep_copy(observe)
    observe_bad["restore"]["reauthorization"]["session_copied"] = true
    out, err, status = run_retire("restore", observe_bad)
    check!(status.exitstatus == 76 && out.empty? &&
           err.include?("ug-retire-check: unsafe restore"),
           "observer accepted a copied session: #{out.inspect} #{err.inspect}")
    check!([Digest::SHA256.file(manifest_path).hexdigest,
            Digest::SHA256.file(evidence_path).hexdigest] == before_private,
           "reauthorization checks changed the manifest or evidence")
  end
  puts "ok reauthorization"
end

if wanted?("maintenance")
  Dir.mktmpdir("ug-inventory-maintenance.") do |work|
    original = File.join(work, "original")
    restored = File.join(work, "restored")
    private_dir = File.join(work, "private")
    FileUtils.mkdir_p(original)
    FileUtils.mkdir_p(private_dir)
    build_tree(original)
    inactive = NOW - (40 * DAY)
    manifest = scan_root(original, inactive)
    manifest_path = File.join(private_dir, "manifest.json")
    evidence_path = File.join(private_dir, "evidence.json")
    File.binwrite(manifest_path, JSON.generate(manifest))
    evidence = base_evidence(manifest, inactive)
    evidence["old_account"] = "alice-old"
    evidence["handovers"] = [NOW - (35 * DAY)]
    evidence["switch_complete"] = true
    evidence["independent_operation"] = true
    evidence["unresolved_failures"] = []
    evidence["backup"]["verified_at"] = NOW - (34 * DAY)
    evidence["restore"]["accepted_at"] = NOW - (33 * DAY)
    File.binwrite(evidence_path, JSON.generate(evidence))
    out, err, status = run_tool("restore", "--manifest", manifest_path, "--evidence", evidence_path,
                                "--source", original, "--target", restored, "--now", NOW.to_s, "--json")
    check!(status.exitstatus == 0 && err.empty?, "maintenance fixture restore failed: #{out} #{err}")
    old_account = File.join(work, "old-account")
    final_backup = File.join(work, "final-backup")
    snapshot = File.join(work, "snapshot-state")
    write_file(old_account, "old account record\n", 0o600)
    write_file(final_backup, "final backup record\n", 0o600)
    write_file(snapshot, "snapshot record\n", 0o600)
    paths = [old_account, final_backup, snapshot]
    before_paths = paths.map { |path| [Digest::SHA256.file(path).hexdigest, File.lstat(path).mtime.to_i] }
    before_original = tree_state(original)
    before_restored = tree_state(restored)
    review = [evidence["handovers"].max, inactive].max + HOLD
    out, err, status = run_tool("maintenance", "tick", "--manifest", manifest_path,
                                "--evidence", evidence_path, "--root", restored,
                                "--old-account", old_account, "--final-backup", final_backup,
                                "--snapshot", snapshot, "--now", NOW.to_s, "--json")
    result = parse_json!(out, "maintenance tick")
    check!(status.exitstatus == 0 && err.empty? && result["ok"] == true &&
           result["command"] == "maintenance" && result["action"] == "tick" &&
           result["state"] == "review" && result["owner_review"] == true &&
           result["hold_until"] == review && result["hold_elapsed"] == true &&
           result["owner_approval"] == false && result["unresolved_failures"] == 0 &&
           result["timer_installed"] == false && result["removal_automatic"] == false &&
           result["remove"] == false && result["removed"] == false &&
           result["deleted"] == false && result["preserve"] == true &&
           result["old_account_preserved"] == true &&
           result["final_backup_preserved"] == true &&
           result["snapshot_preserved"] == true,
           "scheduled maintenance tick did not keep everything: #{out} #{err}")
    check!(paths.map { |path| [Digest::SHA256.file(path).hexdigest, File.lstat(path).mtime.to_i] } == before_paths,
           "scheduled maintenance tick changed old account, final backup or snapshot")
    check!(tree_state(original) == before_original && tree_state(restored) == before_restored,
           "scheduled maintenance tick changed a tree")

    approved = deep_copy(evidence)
    approved["approval"] = {
      "action" => "remove", "account" => "alice-old",
      "sha256" => BACKUP_SHA, "approved_at" => NOW - (2 * DAY)
    }
    approved_path = File.join(private_dir, "approved.json")
    File.binwrite(approved_path, JSON.generate(approved))
    out, err, status = run_tool("maintenance", "tick", "--manifest", manifest_path,
                                "--evidence", approved_path, "--root", restored,
                                "--old-account", old_account, "--final-backup", final_backup,
                                "--snapshot", snapshot, "--now", NOW.to_s, "--json")
    result = parse_json!(out, "approved maintenance tick")
    check!(status.exitstatus == 0 && err.empty? && result["ok"] == true &&
           result["owner_approval"] == true && result["remove"] == false &&
           result["removed"] == false && result["deleted"] == false &&
           result["timer_installed"] == false && result["removal_automatic"] == false &&
           result["preserve"] == true,
           "approved maintenance tick deleted or installed something: #{out} #{err}")
    check!(paths.map { |path| [Digest::SHA256.file(path).hexdigest, File.lstat(path).mtime.to_i] } == before_paths,
           "approved maintenance tick changed old account, final backup or snapshot")

    before_children = Dir.children(work).sort
    out, err, status = run_tool("maintenance", "--prepare", "--json")
    result = parse_json!(out, "maintenance prepare")
    check!(status.exitstatus == 0 && err.empty? && result["ok"] == true &&
           result["command"] == "maintenance" && result["action"] == "prepare" &&
           result["timer_prepared"] == true && result["timer_requested"] == false &&
           result["timer_installed"] == false && result["approved"] == false &&
           result["auto_install"] == false && result["removal_automatic"] == false &&
           result["remove"] == false && result["deleted"] == false &&
           result["preserve"] == true,
           "maintenance prepare was wrong: #{out} #{err}")
    out, err, status = run_tool("maintenance", "--request", "--json")
    result = parse_json!(out, "maintenance request")
    check!(status.exitstatus == 0 && err.empty? && result["ok"] == true &&
           result["command"] == "maintenance" && result["action"] == "request" &&
           result["timer_prepared"] == true && result["timer_requested"] == true &&
           result["timer_installed"] == false && result["approved"] == false &&
           result["auto_install"] == false && result["removal_automatic"] == false &&
           result["remove"] == false && result["deleted"] == false &&
           result["preserve"] == true,
           "maintenance request was wrong: #{out} #{err}")
    out, err, status = run_tool("maintenance", "install", "--json")
    check_refusal!(out, err, status, 76, "owner_approval", "unapproved timer install",
                   "owner approval", "ug-inventory")
    check!(Dir.children(work).sort == before_children,
           "maintenance timer prepare, request or install created a file")
  end
  puts "ok maintenance"
end

if wanted?("torn_journal")
  Dir.mktmpdir("ug-inventory-journal.") do |work|
    original = File.join(work, "original")
    private_dir = File.join(work, "private")
    FileUtils.mkdir_p(original)
    FileUtils.mkdir_p(private_dir)
    build_tree(original)
    journal = File.join(original, "data", "journal.jsonl")
    write_file(journal, "{\"op\":\"begin\"}\n", 0o600)
    inactive = NOW - (10 * DAY)
    manifest = scan_root(original, inactive)
    manifest_path = File.join(private_dir, "manifest.json")
    evidence_path = File.join(private_dir, "evidence.json")
    File.binwrite(manifest_path, JSON.generate(manifest))
    File.binwrite(evidence_path, JSON.generate(base_evidence(manifest, inactive)))
    before_private = [Digest::SHA256.file(manifest_path).hexdigest,
                      Digest::SHA256.file(evidence_path).hexdigest]

    out, err, status = run_tool("verify", "--manifest", manifest_path, "--root", original,
                                "--evidence", evidence_path, "--now", NOW.to_s, "--json")
    result = parse_json!(out, "valid journal")
    check!(status.exitstatus == 0 && err.empty? && result["ok"] == true &&
           result["command"] == "verify",
           "a valid journal did not pass the restore gate: #{out} #{err}")

    write_file(journal, "{\"op\":\"begin\"}\n{\"op\":\"write\"}\n{\"op\":\"partial\"", 0o600)
    torn_tree = tree_state(original)
    out, err, status = run_tool("verify", "--manifest", manifest_path, "--root", original,
                                "--evidence", evidence_path, "--now", NOW.to_s, "--json")
    detail = parse_json!(out, "torn journal")
    check!(status.exitstatus == 1 && err.empty? && detail["ok"] == false &&
           detail["code"] == 1 && detail["id"] == "torn_journal" &&
           detail["text"] == "torn journal" &&
           detail["action"] == "recopy at a consistent boundary",
           "a torn copied journal line was not refused: #{out} #{err}")
    check!(tree_state(original) == torn_tree,
           "torn journal refusal changed the copied tree")

    restored = File.join(work, "restored")
    out, err, status = run_tool("restore", "--manifest", manifest_path, "--source", original,
                                "--target", restored, "--evidence", evidence_path,
                                "--now", NOW.to_s, "--json")
    detail = parse_json!(out, "torn journal restore")
    check!(status.exitstatus == 1 && err.empty? && detail["ok"] == false &&
           detail["code"] == 1 && detail["id"] == "torn_journal" &&
           detail["text"] == "torn journal" &&
           detail["action"] == "recopy at a consistent boundary",
           "restore accepted a torn journal: #{out} #{err}")
    check!(!File.exist?(restored) && !File.symlink?(restored),
           "refused torn journal restore created a target")
    check!(Dir.children(work).sort == ["original", "private"],
           "torn journal gate created, moved or removed a work item")
    check!([Digest::SHA256.file(manifest_path).hexdigest,
            Digest::SHA256.file(evidence_path).hexdigest] == before_private,
           "torn journal gate changed the manifest or evidence")
  end
  puts "ok torn_journal"
end

if wanted?("newer_work")
  Dir.mktmpdir("ug-inventory-newer.") do |work|
    old = File.join(work, "old")
    fresh = File.join(work, "new")
    private_dir = File.join(work, "private")
    FileUtils.mkdir_p(old)
    FileUtils.mkdir_p(fresh)
    FileUtils.mkdir_p(private_dir)
    build_tree(old)
    build_tree(fresh)
    write_file(File.join(fresh, "data", "newer.txt"), "new work\n", 0o600)
    write_file(File.join(fresh, "data", "notes.txt"), "alpha-new\n", 0o600)
    inactive = NOW - (10 * DAY)
    manifest = scan_root(old, inactive)
    manifest_path = File.join(private_dir, "manifest.json")
    evidence_path = File.join(private_dir, "evidence.json")
    evidence = base_evidence(manifest, inactive)
    File.binwrite(manifest_path, JSON.generate(manifest))
    File.binwrite(evidence_path, JSON.generate(evidence))
    unpreserved = deep_copy(evidence)
    unpreserved["restore"]["newer_work"] = {
      "present" => true, "preserved_separately" => false, "merged" => false
    }
    unpreserved_path = File.join(private_dir, "newer-unpreserved.json")
    File.binwrite(unpreserved_path, JSON.generate(unpreserved))
    before_trees = [tree_state(old), tree_state(fresh)]
    before_private = [Digest::SHA256.file(manifest_path).hexdigest,
                      Digest::SHA256.file(evidence_path).hexdigest,
                      Digest::SHA256.file(unpreserved_path).hexdigest]
    before_children = Dir.children(work).sort
    target = File.join(work, "restored")

    out, err, status = run_tool("return", "--manifest", manifest_path, "--source", old,
                                "--newer", fresh, "--target", target, "--evidence", evidence_path,
                                "--now", NOW.to_s, "--json")
    check_refusal!(out, err, status, 76, "newer_work", "return newer work",
                   "newer work", "ug-inventory")
    detail = parse_json!(out, "return newer work")
    check!(detail["action"] == "copy newer work separately before return",
           "newer work refusal has the wrong action: #{out}")
    check!(!File.exist?(target) && !File.symlink?(target) &&
           Dir.children(work).sort == before_children,
           "refused return created a target or work item")
    check!([tree_state(old), tree_state(fresh)] == before_trees,
           "refused return changed the old snapshot or new account")

    out, err, status = run_tool("restore", "--manifest", manifest_path, "--source", old,
                                "--newer", fresh, "--target", target, "--evidence", evidence_path,
                                "--now", NOW.to_s, "--json")
    check_refusal!(out, err, status, 76, "newer_work", "restore newer work",
                   "newer work", "ug-inventory")
    check!(!File.exist?(target) && !File.symlink?(target) &&
           Dir.children(work).sort == before_children,
           "refused newer-work restore created a target or work item")

    out, err, status = run_tool("restore", "--manifest", manifest_path, "--source", old,
                                "--target", target, "--evidence", unpreserved_path,
                                "--now", NOW.to_s, "--json")
    check_refusal!(out, err, status, 76, "newer_work", "unpreserved evidence restore",
                   "newer work", "ug-inventory")
    check!(!File.exist?(target) && !File.symlink?(target),
           "refused unpreserved-evidence restore created a target")

    observe = host_inventory
    observe["backup"] = evidence["backup"]
    observe["restore"] = unpreserved["restore"]
    out, err, status = run_retire("restore", observe)
    check!(status.exitstatus == 76 && out.empty? &&
           err.include?("ug-retire-check: newer work"),
           "observer accepted newer work without separate preservation: #{out.inspect} #{err.inspect}")
    check!([tree_state(old), tree_state(fresh)] == before_trees &&
           [Digest::SHA256.file(manifest_path).hexdigest,
            Digest::SHA256.file(evidence_path).hexdigest,
            Digest::SHA256.file(unpreserved_path).hexdigest] == before_private &&
           Dir.children(work).sort == before_children,
           "newer work gate changed a tree, evidence file or work item")
  end
  puts "ok newer_work"
end

if wanted?("return_keeps_both")
  Dir.mktmpdir("ug-inventory-return.") do |work|
    old = File.join(work, "old")
    fresh = File.join(work, "new")
    private_dir = File.join(work, "private")
    FileUtils.mkdir_p(old)
    FileUtils.mkdir_p(fresh)
    FileUtils.mkdir_p(private_dir)
    build_tree(old)
    write_file(File.join(old, "data", "journal.jsonl"), "{\"op\":\"begin\"}\n", 0o600)
    build_tree(fresh)
    write_file(File.join(fresh, "data", "journal.jsonl"),
               "{\"op\":\"begin\"}\n{\"op\":\"commit\",\"row\":2}\n", 0o600)
    write_file(File.join(fresh, "data", "newer.txt"), "new work\n", 0o600)
    write_file(File.join(fresh, "data", "notes.txt"), "alpha-new\n", 0o600)
    inactive = NOW - (10 * DAY)
    manifest = scan_root(old, inactive)
    manifest_path = File.join(private_dir, "manifest.json")
    evidence_path = File.join(private_dir, "evidence.json")
    evidence = base_evidence(manifest, inactive)
    File.binwrite(manifest_path, JSON.generate(manifest))
    File.binwrite(evidence_path, JSON.generate(evidence))
    held_existing = File.join(work, "held-existing")
    FileUtils.cp_r(fresh, held_existing)
    before_trees = [tree_state(old), tree_state(fresh), tree_state(held_existing)]
    before_private = [Digest::SHA256.file(manifest_path).hexdigest,
                      Digest::SHA256.file(evidence_path).hexdigest]
    before_children = Dir.children(work).sort
    target1 = File.join(work, "restored-old")

    out, err, status = run_tool("return", "--manifest", manifest_path, "--source", old,
                                "--newer", fresh, "--held", held_existing, "--target", target1,
                                "--evidence", evidence_path, "--now", NOW.to_s, "--json")
    result = parse_json!(out, "return keeps both")
    check!(status.exitstatus == 0 && err.empty? && result["ok"] == true &&
           result["command"] == "return" && result["return_gate"] == true &&
           result["restored"] == true && result["restore_accepted"] == true &&
           result["target_verified"] == true && result["source_preserved"] == true &&
           result["restored_old_copy"] == true && result["old_copy_verified"] == true &&
           result["newer_work"] == true && result["newer_work_present"] == true &&
           result["newer_work_preserved"] == true &&
           result["newer_work_preserved_separately"] == true &&
           result["held_newer_copy"] == true && result["held_copy_verified"] == true &&
           result["newer_source_preserved"] == true && result["no_merge"] == true &&
           result["merged"] == false && result["merge"] == false &&
           result["preserve"] == true && result["remove"] == false &&
           result["manifest_sha256"] == manifest["manifest_sha256"] &&
           result["backup_sha256"] == BACKUP_SHA,
           "return gate did not keep both copies separately: #{out} #{err}")
    check!(tree_shape(target1) == tree_shape(old),
           "restored old copy differs from the old snapshot")
    check!(File.binread(File.join(target1, "data", "notes.txt")) == "alpha\n" &&
           !File.exist?(File.join(target1, "data", "newer.txt")) &&
           File.binread(File.join(target1, "data", "journal.jsonl")) == "{\"op\":\"begin\"}\n",
           "restored old copy was merged with newer work")
    check!([tree_state(old), tree_state(fresh), tree_state(held_existing)] == before_trees,
           "return gate changed the old snapshot, new account or held copy")

    target2 = File.join(work, "restored-old-2")
    held_new = File.join(work, "held-new")
    out, err, status = run_tool("restore", "--manifest", manifest_path, "--source", old,
                                "--newer", fresh, "--held", held_new, "--target", target2,
                                "--evidence", evidence_path, "--now", NOW.to_s, "--json")
    result = parse_json!(out, "restore keeps both")
    check!(status.exitstatus == 0 && err.empty? && result["ok"] == true &&
           result["command"] == "restore" && result["return_gate"] == true &&
           result["restored_old_copy"] == true && result["old_copy_verified"] == true &&
           result["newer_work_preserved"] == true && result["newer_work_preserved_separately"] == true &&
           result["held_newer_copy"] == true && result["held_copy_verified"] == true &&
           result["newer_source_preserved"] == true && result["no_merge"] == true &&
           result["merged"] == false && result["preserve"] == true && result["remove"] == false,
           "return gate via restore did not keep both copies separately: #{out} #{err}")
    check!(tree_shape(target2) == tree_shape(old) &&
           !File.exist?(File.join(target2, "data", "newer.txt")),
           "restore return old copy differs from old snapshot or was merged")
    check!(tree_shape(held_new) == tree_shape(fresh) &&
           File.binread(File.join(held_new, "data", "newer.txt")) == "new work\n" &&
           File.binread(File.join(held_new, "data", "journal.jsonl")) ==
             "{\"op\":\"begin\"}\n{\"op\":\"commit\",\"row\":2}\n",
           "held newer copy differs from the newer account")
    check!([tree_state(old), tree_state(fresh), tree_state(held_existing)] == before_trees,
           "restore return gate changed the old snapshot, new account or held copy")
    check!(Dir.children(work).sort == (before_children + ["restored-old", "restored-old-2", "held-new"]).sort,
           "return gate removed or created unexpected work items")

    observe = host_inventory
    observe["backup"] = evidence["backup"]
    preserved = deep_copy(evidence["restore"])
    preserved["newer_work"] = {
      "present" => true, "preserved_separately" => true, "merged" => false
    }
    observe["restore"] = preserved
    out, err, status = run_retire("restore", observe)
    check!(status.exitstatus == 0 && err.empty? && out == "restore: passed\n",
           "observer rejected separately preserved newer work: #{out.inspect} #{err.inspect}")
    merged = deep_copy(preserved)
    merged["newer_work"]["merged"] = true
    observe["restore"] = merged
    out, err, status = run_retire("restore", observe)
    check!(status.exitstatus == 76 && out.empty? &&
           err.include?("ug-retire-check: unsafe restore"),
           "observer accepted merged newer work: #{out.inspect} #{err.inspect}")
    check!([tree_state(old), tree_state(fresh), tree_state(held_existing)] == before_trees &&
           [Digest::SHA256.file(manifest_path).hexdigest,
            Digest::SHA256.file(evidence_path).hexdigest] == before_private,
           "return gate changed a tree or evidence file")
  end
  puts "ok return_keeps_both"
end

abort "unknown case: #{ARGV.join(', ')}" unless ARGV.empty?
