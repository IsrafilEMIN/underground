#!/usr/bin/env ruby

require "digest"
require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "tmpdir"

ROOT = File.expand_path("..", __dir__)
TOOL = File.join(ROOT, "core", "bin", "ug-inventory")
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
  Open3.capture3(RbConfig.ruby, TOOL, *args)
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
    check!(status.exitstatus == 76 && err.empty? && detail["id"] == "owner_approval",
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

abort "unknown case: #{ARGV.join(', ')}" unless ARGV.empty?
