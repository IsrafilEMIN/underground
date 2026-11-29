#!/bin/bash
set -euo pipefail

cat >/dev/null || true

/usr/bin/jq -nc --arg notices "${UG_NOTICES:-}" '
  ($notices | split("\n") | map(gsub("^[[:space:]]+|[[:space:]]+$"; "")) | map(select(length > 0))) as $lines
  | if ($lines | length) == 0 then {}
    else {
      injectSteps: [
        {
          systemMessage: {
            systemMessage: "",
            metadata: {
              user_markdown: ("> [!WARNING]\n> **Underground notices**\n" + ($lines | map("> - " + .) | join("\n")))
            }
          }
        }
      ]
    }
    end
'
