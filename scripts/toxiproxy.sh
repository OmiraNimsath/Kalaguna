#!/usr/bin/env bash
# Controls Toxiproxy in staging, which sits between forecast-api and the
# Open-Meteo stub. Used by the failure drills.
#
#   scripts/toxiproxy.sh status          # the proxy and any toxics on it
#   scripts/toxiproxy.sh latency 3000    # add 3000 ms to every response
#   scripts/toxiproxy.sh down            # refuse every connection (outage)
#   scripts/toxiproxy.sh up              # accept connections again
#   scripts/toxiproxy.sh clear           # remove all toxics and bring it up
#
# It reaches Toxiproxy's admin API through a short kubectl port-forward, so
# the API is never exposed outside the cluster.
#
# Needs kubectl, curl and jq.
set -euo pipefail

PROXY=open-meteo
LOCAL_PORT=18474

ns="$(kubectl get namespaces -o name | grep -m1 'dp-default-kalaguna-staging-' | cut -d/ -f2)"
[ -n "$ns" ] || { echo "no kalaguna staging namespace found" >&2; exit 1; }

kubectl port-forward -n "$ns" svc/toxiproxy "$LOCAL_PORT:8474" >/dev/null 2>&1 &
pf=$!
trap 'kill "$pf" 2>/dev/null || true' EXIT
for _ in $(seq 1 20); do
  curl -sf "http://localhost:$LOCAL_PORT/version" >/dev/null && break
  sleep 0.5
done
api="http://localhost:$LOCAL_PORT/proxies/$PROXY"

show() {
  curl -sf "$api" | jq -r '"proxy \(.name): \(if .enabled then "up" else "DOWN" end), \(.listen) -> \(.upstream)",
    (if (.toxics | length) == 0 then "toxics: none"
     else (.toxics[] | "toxic \(.name): \(.type) \(.attributes | tostring)") end)'
}

case "${1:-status}" in
  status)
    show
    ;;
  latency)
    ms="${2:?usage: $0 latency <milliseconds>}"
    curl -sf -X DELETE "$api/toxics/latency" >/dev/null 2>&1 || true
    jq -n --argjson ms "$ms" '{name: "latency", type: "latency", stream: "downstream",
      toxicity: 1.0, attributes: {latency: $ms, jitter: 0}}' |
      curl -sf -X POST -H 'Content-Type: application/json' --data-binary @- "$api/toxics" >/dev/null
    show
    ;;
  down)
    curl -sf -X POST -H 'Content-Type: application/json' -d '{"enabled": false}' "$api" >/dev/null
    show
    ;;
  up)
    curl -sf -X POST -H 'Content-Type: application/json' -d '{"enabled": true}' "$api" >/dev/null
    show
    ;;
  clear)
    for t in $(curl -sf "$api/toxics" | jq -r '.[].name'); do
      curl -sf -X DELETE "$api/toxics/$t" >/dev/null
    done
    curl -sf -X POST -H 'Content-Type: application/json' -d '{"enabled": true}' "$api" >/dev/null
    show
    ;;
  *)
    echo "usage: $0 status|latency <ms>|down|up|clear" >&2
    exit 2
    ;;
esac
