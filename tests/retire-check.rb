#!/usr/bin/env ruby

require "json"
require "open3"
require "rbconfig"

ROOT = File.expand_path("..", __dir__)
CHECKER = File.join(ROOT, "core", "bin", "ug-retire-check")
NOW = Time.now.to_i
DAY = 86_400
HOLD = 30 * DAY
RESTORE_DIGEST = "e" * 64

ITEM_TEMPLATES = [
  ["identity-main", "identity", "copy", 1024, "1" * 64, "0600"],
  ["install-state", "installation", "recreate", 0, "2" * 64, "0755"],
  ["files-notes", "files", "copy", 2048, "3" * 64, "0644"],
  ["client-cache", "clients", "exclude", 4096, "4" * 64, "0755"],
  ["workflow-state", "workflows", "copy", 512, "5" * 64, "0600"]
].freeze

def valid_inventory
  items = ITEM_TEMPLATES.map do |name, group, method_name, bytes, sha256, mode|
    record = {
      "name" => name,
      "group" => group,
      "owner" => "owner-#{group}",
      "source" => "/srv/#{name}",
      "destination" => "/backup/#{name}",
      "bytes" => bytes,
      "sha256" => sha256,
      "mode" => mode,
      "consumers" => ["consumer-#{group}"],
      "method" => method_name,
      "verification" => "verified #{name}",
      "rollback" => "rollback #{name}"
    }
    if method_name == "exclude"
      record["reason"] = "cache is rebuildable"
      record["replacement"] = "client rebuilds the cache"
      record["replacement_verified"] = true
    end
    record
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

def valid_restore
  payload = valid_inventory
  payload["backup"] = {
    "sha256" => RESTORE_DIGEST,
    "verified_at" => NOW - (95 * DAY),
    "independent" => true,
    "encrypted" => true,
    "protected" => true
  }
  payload["restore"] = {
    "sha256" => RESTORE_DIGEST,
    "accepted_at" => NOW - (90 * DAY),
    "fresh_root" => true,
    "original_absent" => true,
    "launches_disabled" => true,
    "reauthorization_required" => true,
    "stores_reopened" => true,
    "metadata_matches" => true,
    "workflow_passed" => true,
    "free_bytes" => 2048,
    "required_bytes" => 1024
  }
  payload
end

def valid_retire
  payload = valid_restore
  payload["old_account"] = "alice-old"
  payload["handovers"] = [NOW - (150 * DAY), NOW - (100 * DAY)]
  payload["inactive_since"] = NOW - (120 * DAY)
  payload["switch_complete"] = true
  payload["independent_operation"] = true
  payload["unresolved_failures"] = []
  payload["approval"] = {
    "action" => "remove",
    "account" => "alice-old",
    "sha256" => RESTORE_DIGEST,
    "approved_at" => NOW - (69 * DAY)
  }
  payload
end

RUN_ALL = ARGV.empty?

def check(name, stage, expected, diagnostic = nil)
  return unless RUN_ALL || ARGV.delete(name)
  payload = valid_retire
  yield payload if block_given?
  out, err, status = Open3.capture3(RbConfig.ruby, CHECKER, stage, stdin_data: JSON.generate(payload))
  success = expected == 0
  output_ok = success ? (out == "#{stage}: passed\n" && err.empty?) : (out.empty? && err.include?(diagnostic))
  unless status.exitstatus == expected && output_ok
    abort "#{name}: expected #{expected} #{diagnostic}, got #{status.inspect}: #{out.inspect} #{err.inspect}"
  end
  puts "ok #{name}"
end
%w[inventory restore retire].each { |stage| check("valid-#{stage}", stage, 0) }
check("unlisted-item", "inventory", 76, "unlisted item") { |p| p["observed"] << ".hidden" }
check("duplicate", "inventory", 76, "unlisted item") { |p| p["items"] << p["items"].first }
check("no-owner", "inventory", 76, "incomplete item") { |p| p["items"].first.delete("owner") }
check("secret-field", "inventory", 76, "unexpected evidence field") { |p| p["items"].first["token"] = "synthetic" }
check("exclusion", "inventory", 76, "exclusion not proven") do |p|
  p["items"].find { |i| i["method"] == "exclude" }.delete("replacement_verified")
end
%w[consistent_copy originals_intact separate_logins single_writer].each do |flag|
  check(flag, "inventory", 76, "unsafe transfer") { |p| p[flag] = false }
end
check("clone", "restore", 76, "not independent") { |p| p["backup"]["independent"] = false }
check("wrong-restore-digest", "restore", 76, "restore not accepted") { |p| p["restore"]["sha256"] = "a" * 64 }
check("space", "restore", 76, "free space") { |p| p["restore"]["free_bytes"] = 1023 }
check("metadata", "restore", 77, "metadata mismatch") { |p| p["restore"]["metadata_matches"] = false }
check("workflow", "restore", 1, "workflow failed") { |p| p["restore"]["workflow_passed"] = false }
%w[fresh_root original_absent launches_disabled reauthorization_required stores_reopened].each do |flag|
  reason = %w[fresh_root original_absent].include?(flag) ? "not independent" : "unsafe restore"
  check(flag, "restore", 76, reason) { |p| p["restore"][flag] = false }
end
check("hold-boundary", "retire", 0) { |p| p["approval"]["approved_at"] = p["handovers"].max + HOLD }
check("recent-handover", "retire", 76, "30-day hold") do |p|
  p["handovers"].unshift(NOW - 20 * DAY)
  p["backup"]["verified_at"] = NOW - 19 * DAY
  p["restore"]["accepted_at"] = NOW - 18 * DAY
  p["approval"]["approved_at"] = NOW - DAY
end
check("reactivated", "retire", 76, "30-day hold") { |p| p["inactive_since"] = NOW - DAY }
check("failure", "retire", 76, "unresolved failure") { |p| p["unresolved_failures"] << "missing link" }
check("old-backup", "retire", 76, "backup predates switch") { |p| p["backup"]["verified_at"] = NOW - 101 * DAY }
check("old-path", "retire", 76, "incomplete switch") { |p| p["independent_operation"] = false }
check("no-approval", "retire", 2, "explicit owner approval") { |p| p.delete("approval") }
check("wrong-account-approval", "retire", 76, "owner approval") { |p| p["approval"]["account"] = "other" }
check("wrong-backup", "retire", 76, "owner approval") { |p| p["approval"]["sha256"] = "b" * 64 }
check("early-approval", "retire", 76, "owner approval") { |p| p["approval"]["approved_at"] = p["handovers"].max + HOLD - 1 }
check("before-restore", "retire", 76, "owner approval") { |p| p["restore"]["accepted_at"] = NOW - DAY }
abort "unknown case: #{ARGV.join(', ')}" unless ARGV.empty?
