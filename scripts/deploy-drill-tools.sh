#!/usr/bin/env bash
# Deploys the drill tools to staging and points staging's forecast-api at them.
#
#   scripts/deploy-drill-tools.sh
#
# 1. Applies the Open-Meteo stub and Toxiproxy components. They have
#    prebuilt images, and OpenRiti deploys each one to development first,
#    like every component.
# 2. Promotes both to staging with their staging settings.
# 3. Promotes forecast-api's current development release to staging, which
#    applies staging's Config.toml: upstream Toxiproxy, shorter cache times.
#
# Safe to run again. Needs kubectl and jq.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

kubectl apply -f "$ROOT/platform/drills/open-meteo-stub.yaml" -f "$ROOT/platform/drills/toxiproxy.yaml"

for component in open-meteo-stub toxiproxy; do
  echo "waiting for ${component} in development..."
  for _ in $(seq 1 60); do
    ready="$(kubectl get releasebinding "${component}-development" -n default \
      -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)"
    [ "$ready" = True ] && break
    sleep 5
  done
  [ "$ready" = True ] || { echo "${component} did not become ready in development" >&2; exit 1; }
done

"$ROOT/scripts/promote.sh" staging open-meteo-stub
"$ROOT/scripts/promote.sh" staging toxiproxy
"$ROOT/scripts/promote.sh" staging forecast-api
"$ROOT/scripts/toxiproxy.sh" status
