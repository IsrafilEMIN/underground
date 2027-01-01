# shellcheck shell=bash

c13_snapshot_ruby_helpers() {
  cat <<'RUBY'
def normalize(value)
  case value
  when Hash
    value.each_with_object({}) do |(key, item), out|
      next if key == "age_seconds"
      out[key] = normalize(item)
    end
  when Array
    value.map { |item| normalize(item) }
  else
    value
  end
end
def normalize_mcp(rows)
  rows.map do |row|
    copy = row.dup
    result = copy["result"]
    if result.is_a?(Hash) && result["content"].is_a?(Array)
      result = result.dup
      result["content"] = result["content"].map do |part|
        next part unless part.is_a?(Hash) && part["text"].is_a?(String) && part["text"].lstrip.start_with?("{")
        item = part.dup
        begin
          item["text"] = JSON.generate(normalize(JSON.parse(part["text"])))
        rescue JSON::ParserError
          nil
        end
        item
      end
      copy["result"] = result
    end
    normalize(copy)
  end
end
def c13_read_json(path)
  normalize(JSON.parse(File.read(path)))
end
def c13_read_lines(path)
  File.read(path).lines.map(&:strip).reject(&:empty?).map { |line| JSON.parse(line) }
end
def c13_snapshot_views(work)
  {
    "status" => c13_read_json(File.join(work, "status.json")),
    "client" => c13_read_json(File.join(work, "client.json")),
    "api" => c13_read_json(File.join(work, "api.json")),
    "client_log" => c13_read_json(File.join(work, "client-log.json")),
    "client_events" => c13_read_json(File.join(work, "client-events.json")),
    "api_log" => c13_read_json(File.join(work, "api-log.json")),
    "api_events" => c13_read_json(File.join(work, "api-events.json")),
    "mcp" => normalize_mcp(c13_read_lines(File.join(work, "mcp.jsonl"))),
    "services" => c13_read_json(File.join(work, "services.json")),
    "switch" => c13_read_json(File.join(work, "switch-services.json")),
    "log" => c13_read_lines(File.join(work, "log.jsonl")),
    "events" => c13_read_lines(File.join(work, "events-replay.jsonl"))
  }
end
RUBY
}
