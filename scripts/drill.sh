#!/usr/bin/env bash
# Runs one failure drill against forecast-api in staging and saves a timeline
# of what happened.
#
#   scripts/drill.sh slow-upstream   # 3 s upstream delay for 3 minutes (~9 min)
#   scripts/drill.sh outage          # upstream refused for 8 minutes, then
#                                    # restored: outage and recovery (~25 min)
#   scripts/drill.sh pod-loss        # one forecast-api pod deleted (~8 min)
#
# What each drill does and what it should show are in docs/drills/. This:
#   1. checks that staging is healthy and clears any toxics
#   2. starts background traffic (load/drill.js, 5 requests a second)
#   3. waits a few minutes, breaks one thing, puts it back and keeps watching
#   4. writes docs/drills/results/<start>-<drill>.md: one row every 30 s with
#      what clients saw (k6) next to what the service counted and what
#      alerted (Prometheus)
#
# On any exit it removes all toxics, so staging is never left broken.
# WARMUP, BREAK and AFTER (seconds) override the phase lengths, and
# RESULTS_DIR the output folder, for trying the script out.
#
# Needs k6, kubectl, curl and jq.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OBS=openchoreo-observability-plane
PROM_PORT=19090

drill="${1:-}"
case "$drill" in
  slow-upstream) warmup=180 break_for=180 after=180 ;;
  outage)        warmup=300 break_for=480 after=720 ;;
  pod-loss)      warmup=180 break_for=0   after=300 ;;
  *) echo "usage: $0 slow-upstream|outage|pod-loss" >&2; exit 2 ;;
esac
warmup="${WARMUP:-$warmup}"
break_for="${BREAK:-$break_for}"
after="${AFTER:-$after}"
results="${RESULTS_DIR:-$ROOT/docs/drills/results}"

ns="$(kubectl get namespaces -o name | grep -m1 'dp-default-kalaguna-staging-' | cut -d/ -f2)"
[ -n "$ns" ] || { echo "no kalaguna staging namespace found" >&2; exit 1; }

ready_pods() {
  kubectl get pods -n "$ns" -l openchoreo.dev/component=forecast-api -o json |
    jq '[.items[] | select(.metadata.deletionTimestamp == null)
         | select(any(.status.conditions[]?; .type == "Ready" and .status == "True"))] | length'
}

toxiproxy() { "$ROOT/scripts/toxiproxy.sh" "$@" >/dev/null; }

# Container restarts across the whole cluster. If memory pressure on the
# host restarts things during a drill, the result shows it, instead of the
# restarts being mistaken for the drill's own effect.
restarts() {
  kubectl get pods -A -o json | jq '[.items[].status.containerStatuses[]?.restartCount] | add // 0'
}

work="$(mktemp -d)"
k6_pid=""
pf_pid=""
cleanup() {
  if [ -n "$k6_pid" ]; then kill "$k6_pid" 2>/dev/null || true; fi
  if [ -n "$pf_pid" ]; then kill "$pf_pid" 2>/dev/null || true; fi
  toxiproxy clear 2>/dev/null ||
    echo "WARNING: could not clear Toxiproxy; run scripts/toxiproxy.sh clear" >&2
}
trap cleanup EXIT
trap 'exit 130' INT TERM

event() {
  local now
  now="$(date -u +%s)"
  printf '%s\t%s\n' "$now" "$*" >> "$work/events.tsv"
  printf '%s  %s\n' "$(date -u -d "@$now" +%H:%M:%S)" "$*"
}

# Before: two ready pods and no toxics.
pods="$(ready_pods)"
[ "$pods" -ge 2 ] || { echo "staging has $pods ready forecast-api pods, expected 2" >&2; exit 1; }
toxiproxy clear

release="$(kubectl get releasebinding forecast-api-staging -n default -o jsonpath='{.spec.releaseName}')"
image="$(kubectl get componentrelease "$release" -n default -o jsonpath='{.spec.workload.container.image}')"
total=$((warmup + break_for + after))
echo "drill $drill against staging: release $release, about $(( (total + 120) / 60 )) minutes"

restarts_before="$(restarts)"
: > "$work/events.tsv"
k6 run --quiet --out "csv=$work/k6.csv" --summary-export "$work/summary.json" \
  -e DURATION="${total}s" "$ROOT/load/drill.js" > "$work/k6.log" 2>&1 &
k6_pid=$!
event "traffic started: 5 requests a second (load/drill.js)"
sleep "$warmup"

case "$drill" in
  slow-upstream)
    toxiproxy latency 3000
    event "Toxiproxy: 3000 ms added to every upstream response"
    sleep "$break_for"
    toxiproxy clear
    event "Toxiproxy: delay removed"
    sleep "$after"
    ;;
  outage)
    toxiproxy down
    event "Toxiproxy: upstream down, every connection refused"
    sleep "$break_for"
    toxiproxy up
    event "Toxiproxy: upstream up again"
    sleep "$after"
    ;;
  pod-loss)
    pod="$(kubectl get pods -n "$ns" -l openchoreo.dev/component=forecast-api \
      -o jsonpath='{.items[0].metadata.name}')"
    kubectl delete pod -n "$ns" "$pod" --wait=false >/dev/null
    event "pod $pod deleted"
    deadline=$(( $(date +%s) + after ))
    gone="" back=""
    while [ "$(date +%s)" -lt "$deadline" ]; do
      if [ -z "$gone" ] && ! kubectl get pod -n "$ns" "$pod" >/dev/null 2>&1; then
        event "pod $pod gone"
        gone=1
      fi
      if [ -z "$back" ] && [ "$(ready_pods)" -ge 2 ]; then
        event "two pods ready again"
        back=1
      fi
      sleep 2
    done
    ;;
esac

k6_status=0
wait "$k6_pid" || k6_status=$?
k6_pid=""
traffic_end="$(date -u +%s)"
event "traffic stopped (k6 exit code $k6_status)"
restarted=$(( $(restarts) - restarts_before ))

# Rows are 30-second steps. Wait until Prometheus has scraped and evaluated
# the last one.
t0=$(( ( $(head -1 "$work/events.tsv" | cut -f1) + 29 ) / 30 * 30 ))
t1=$(( ( traffic_end + 29 ) / 30 * 30 + 30 ))
while [ "$(date -u +%s)" -lt $(( t1 + 40 )) ]; do sleep 5; done

# What clients saw, per 30 seconds: requests, failed, 5xx, network errors,
# stale answers, slower than 500 ms, slowest (ms).
awk -F, '
  NR == 1 { for (i = 1; i <= NF; i++) col[$i] = i; next }
  {
    b = int(($col["timestamp"] + 29) / 30) * 30
    m = $col["metric_name"]
  }
  m == "http_reqs" {
    req[b]++
    s = $col["status"] + 0
    if (s >= 500) e5[b]++
    else if (s == 0) e0[b]++
  }
  m == "http_req_failed" && $col["metric_value"] + 0 == 1 { fail[b]++ }
  m == "http_req_duration" {
    d = $col["metric_value"] + 0
    if (d > 500) slow[b]++
    if (d > mx[b]) mx[b] = d
  }
  m == "stale_answers" { stale[b]++ }
  END {
    for (b in req)
      printf "%d\t%d\t%d\t%d\t%d\t%d\t%d\t%.0f\n", b, req[b], fail[b], e5[b], e0[b], stale[b], slow[b], mx[b]
  }' "$work/k6.csv" > "$work/k6.tsv"

# What the service counted and what alerted, from Prometheus.
kubectl port-forward -n "$OBS" svc/prometheus-operated "$PROM_PORT:9090" >/dev/null 2>&1 &
pf_pid=$!
for _ in $(seq 1 30); do
  curl -sf "http://localhost:$PROM_PORT/-/ready" >/dev/null && break
  sleep 0.5
done
prom() {
  curl -sfG "http://localhost:$PROM_PORT/api/v1/query_range" \
    --data-urlencode "query=$2" --data-urlencode "start=$t0" \
    --data-urlencode "end=$t1" --data-urlencode "step=30" |
    jq --arg name "$1" '{($name): [.data.result[] | {labels: .metric, values: .values}]}' \
    > "$work/prom-$1.json"
}
sel='environment="staging"'
prom upstream   "sum by (outcome) (rate(forecast_api_upstream_calls_total{$sel}[1m])) * 60"
prom breakers   "count(forecast_api_circuit_breaker_state{$sel} == 2) or vector(0)"
prom served5xx  "sum(rate(forecast_api_requests_total{$sel, route!~\"health_.*\", status_class=\"5xx\"}[1m])) * 60"
prom burn5m     "environment:forecast_api_availability:burn_rate5m{$sel}"
prom burn1h     "environment:forecast_api_availability:burn_rate1h{$sel}"
prom latburn5m  "environment:forecast_api_latency:burn_rate5m{$sel}"
prom targets    "sum(up{component=\"forecast-api\", $sel})"
prom alerts     "ALERTS{project=\"kalaguna\", $sel, alertstate=\"firing\"}"
prom discord    "sum(alertmanager_notifications_total{integration=\"discord\"})"
jq -s 'add' "$work"/prom-*.json > "$work/prom.json"

mkdir -p "$results"
stamp="$(date -u -d "@$(head -1 "$work/events.tsv" | cut -f1)" +%Y-%m-%dT%H%MZ)"
out="$results/${stamp}-${drill}.md"

jq -n -r \
  --arg drill "$drill" --arg release "$release" --arg image "$image" \
  --argjson t0 "$t0" --argjson t1 "$t1" --argjson restarted "$restarted" \
  --rawfile k6 "$work/k6.tsv" --rawfile events "$work/events.tsv" \
  --slurpfile prom "$work/prom.json" --slurpfile summary "$work/summary.json" '
  def num: try tonumber catch null;
  def hms: strftime("%H:%M:%S");
  def f1: if . == null or isnan then "-" else ((. * 10 | round) / 10 | tostring) end;
  def f0: if . == null or isnan then "-" else (round | tostring) end;
  def pct($n; $d): if $d == 0 then "0%" else ((($n / $d * 1000) | round) / 10 | tostring) + "%" end;
  # One series: time -> value.
  def series($name):
    (($prom[0][$name] // [])[0].values // [])
    | map({key: (.[0] | floor | tostring), value: (.[1] | num)}) | from_entries;
  # Several series: time -> {label value: value}.
  def by($name; $label):
    reduce (($prom[0][$name] // [])[]) as $s ({};
      reduce $s.values[] as $v (.;
        .[$v[0] | floor | tostring][$s.labels[$label]] = ($v[1] | num)));
  # Consecutive 30-second steps of one alert, as [from, to] pairs.
  def segments:
    reduce .[] as $t ([]; if length > 0 and $t - .[length - 1][1] <= 30
      then .[length - 1][1] = $t else . + [[$t, $t]] end);

  ($k6 | split("\n") | map(select(length > 0) | split("\t") | map(tonumber))
    | map({key: (.[0] | tostring), value: .[1:]}) | from_entries) as $k
  | ($events | split("\n") | map(select(length > 0) | split("\t")
    | {t: (.[0] | tonumber), text: .[1]})) as $ev
  | series("breakers") as $breakers | series("served5xx") as $served5xx
  | series("burn5m") as $burn5m | series("burn1h") as $burn1h
  | series("latburn5m") as $latburn5m | series("targets") as $targets
  | series("discord") as $discord
  | by("upstream"; "outcome") as $upstream | by("alerts"; "alertname") as $alerts
  | [range($t0; $t1 + 1; 30)] as $times
  | ([$k[]] | transpose | map(add // 0)) as $tot
  | ($summary[0].metrics.http_req_duration) as $dur

  | "# Drill results: \($drill), \($ev[0].t | strftime("%Y-%m-%d")) (UTC)",
    "",
    "Generated by `scripts/drill.sh \($drill)`. The plan and the expected results are in [../\(if $drill == "outage" then "upstream-outage" else $drill end).md](../\(if $drill == "outage" then "upstream-outage" else $drill end).md).",
    "",
    "- Staging release `\($release)`, image `\($image | split(":")[-1])`, 2 pods",
    "- Traffic: `load/drill.js`, 5 requests a second, from \($ev[0].t | hms) to \($ev[-1].t | hms) UTC",
    "- Container restarts anywhere in the cluster during the drill: \($restarted)",
    "",
    "## Events (UTC)",
    "",
    ($ev[] | "- \(.t | hms) \(.text)"),
    "",
    "## What clients saw (k6)",
    "",
    "| Requests | Failed | of which 5xx | Network errors | Stale answers | Slower than 500 ms | p95 | Slowest |",
    "|---|---|---|---|---|---|---|---|",
    "| \($tot[0]) | \($tot[1]) (\(pct($tot[1]; $tot[0]))) | \($tot[2]) | \($tot[3]) | \($tot[4]) | \($tot[5]) (\(pct($tot[5]; $tot[0]))) | \($dur["p(95)"] | f0) ms | \($dur.max | f0) ms |",
    "",
    "Failed means any answer other than 2xx, except the 404 for the deliberately unknown district.",
    "",
    "## Alerts",
    "",
    (if ($alerts | length) == 0 then "No Kalaguna alert fired for staging during the drill."
     else
       ([$alerts | to_entries[] | .key as $t | .value | keys[] | {name: ., t: ($t | tonumber)}]
        | group_by(.name)[]
        | .[0].name as $name
        | (map(.t) | sort | segments)[]
        | "- `\($name)` firing from \(.[0] | hms) to \(.[1] | hms) UTC\(if .[1] >= $t1 then " (still firing when the record ended)" else "" end)")
     end),
    "",
    "## Timeline",
    "",
    "Each row covers the 30 seconds up to its time (UTC). The k6 columns count requests that finished in those 30 seconds. The other columns are what Prometheus saw at that time:",
    "",
    "- **Upstream calls/min:** calls to the upstream over the last minute, by outcome",
    "- **Breakers open:** how many of the pods had an open circuit breaker",
    "- **5xx/min:** 5xx responses the service counted over the last minute. Gateway errors never reach the service, so they are not in this column",
    "- **Burn rates:** availability over 5 minutes and 1 hour, then latency over 5 minutes. 14.4 is the page threshold",
    "- **Discord:** messages Alertmanager sent to the Discord receiver in those 30 seconds",
    "",
    "| Time | Event | Req | Failed | 5xx | Stale | >500 ms | Slowest ms | Upstream calls/min | Breakers open | 5xx/min | Burn 5m | Burn 1h | Latency burn 5m | Targets up | Alerts firing | Discord |",
    "|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|",
    ($times[] as $t | ($t | tostring) as $s
      | ($k[$s] // [0, 0, 0, 0, 0, 0, 0]) as [$req, $fail, $e5, $e0, $stale, $slow, $max]
      | ([$ev[] | select(.t > $t - 30 and .t <= $t) | .text] | join("; ")) as $what
      | (($upstream[$s] // {}) | to_entries | map(select(.value != null and .value >= 0.5))
         | sort_by(-.value) | map("\(.key) \(.value | round)") | join(", ")) as $up
      | (($alerts[$s] // {}) | keys | map(sub("^ForecastApi"; "")) | join(", ")) as $firing
      | (if $discord[$s] != null and $discord[($t - 30) | tostring] != null
         then ($discord[$s] - $discord[($t - 30) | tostring]) else null end) as $sent
      | "| \($t | hms) | \($what) | \($req) | \($fail) | \($e5) | \($stale) | \($slow) | \($max) | \($up) | \($breakers[$s] | f0) | \($served5xx[$s] | f0) | \($burn5m[$s] | f1) | \($burn1h[$s] | f1) | \($latburn5m[$s] | f1) | \($targets[$s] | f0) | \($firing) | \(if $sent == null or $sent == 0 then "" else ($sent | f0) end) |")
' > "$out"

echo "saved $out"
echo "raw k6 output: $work/k6.csv"
