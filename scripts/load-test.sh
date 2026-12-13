#!/usr/bin/env bash
# Runs a k6 load test against forecast-api in staging and saves the result.
#
#   scripts/load-test.sh steady     # ~20 requests/s for 15 minutes
#   scripts/load-test.sh spike      # 20/s, then 200/s for 2 minutes, then back
#
# Only staging: its upstream is the recorded-response stub, so no load reaches
# Open-Meteo. The k6 summary is saved as
# load/results/<start time>-<image tag>-<test>.json, with the release and the start
# and end times, so each result can be matched to a version and to Grafana.
# Extra arguments go to k6, for example -e DURATION=2m for a short trial.
#
# Needs k6, kubectl and jq.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
test="${1:-}"
case "$test" in
  steady|spike) shift ;;
  *) echo "usage: $0 steady|spike [k6 options]" >&2; exit 2 ;;
esac

release="$(kubectl get releasebinding forecast-api-staging -n default -o jsonpath='{.spec.releaseName}')"
image="$(kubectl get componentrelease "$release" -n default -o jsonpath='{.spec.workload.container.image}')"
tag="${image##*:}"
stamp="$(date -u +%Y-%m-%dT%H%MZ)"
mkdir -p "$ROOT/load/results"
out="$ROOT/load/results/${stamp}-${tag}-${test}.json"

echo "k6 $test against staging: release $release, image $tag"
started="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
status=0
k6 run --summary-export "$out.k6" "$@" "$ROOT/load/$test.js" || status=$?
ended="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

# Keep k6's summary, plus what it was run against and when.
jq --arg test "$test" --arg release "$release" --arg image "$image" \
   --arg started "$started" --arg ended "$ended" --argjson exit "$status" \
   '{test: $test, environment: "staging", release: $release, image: $image,
     started: $started, ended: $ended, k6_exit_code: $exit,
     thresholds_passed: ($exit == 0), summary: .}' "$out.k6" > "$out"
rm -f "$out.k6"
echo "saved $out"
exit "$status"
