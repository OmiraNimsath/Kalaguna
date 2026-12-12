#!/usr/bin/env bash
# Checks the Grafana dashboards in platform/grafana/dashboards/ before they
# are loaded. CI runs it on every pull request.
#
#   scripts/check-dashboards.sh
#
# Each file must be valid JSON with a title and panels, use only the
# provisioned Prometheus data source (uid "prometheus"), and be read-only.
# Dashboard uids must be unique, because Grafana keys dashboards by uid.
#
# Needs jq.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
status=0
uids=()

for f in "$ROOT"/platform/grafana/dashboards/*.json; do
  name="$(basename "$f")"
  if ! jq empty "$f" 2>/dev/null; then
    echo "FAIL $name: not valid JSON"
    status=1
    continue
  fi
  problems="$(jq -r '
    [ (if (.uid | type) != "string" or .uid == "" then "no uid" else empty end),
      (if (.title | type) != "string" or .title == "" then "no title" else empty end),
      (if (.panels | length) == 0 then "no panels" else empty end),
      (if .editable != false then "editable is not false" else empty end),
      ( [.. | objects | select(has("datasource")) | .datasource
         | select(type == "object" and .uid != "prometheus")] | length
        | if . > 0 then "\(.) data source reference(s) other than uid prometheus" else empty end),
      ( [.panels[] | select(.type != "row" and .type != "text" and ((.targets // []) | length) == 0)]
        | length | if . > 0 then "\(.) panel(s) without queries" else empty end)
    ] | .[]' "$f")"
  if [ -n "$problems" ]; then
    while read -r p; do echo "FAIL $name: $p"; done <<<"$problems"
    status=1
  else
    echo "ok   $name: $(jq -r '"\(.title), \(.panels | length) panels"' "$f")"
  fi
  uids+=("$(jq -r .uid "$f")")
done

duplicates="$(printf '%s\n' "${uids[@]}" | sort | uniq -d)"
if [ -n "$duplicates" ]; then
  echo "FAIL duplicate dashboard uid(s): $duplicates"
  status=1
fi
exit "$status"
