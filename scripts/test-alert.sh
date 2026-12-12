#!/usr/bin/env bash
# Sends a test alert through OpenRiti's Alertmanager to Kalaguna's Discord
# channel, then resolves it.
#
#   scripts/test-alert.sh
#
# The alert goes through the same route and receiver as the real ones, so it
# checks the Alertmanager config and the webhook in the
# kalaguna-discord-webhook Secret. Expect a "Firing" message within about
# 30 seconds and a "Resolved" message a few minutes later.
#
# Needs kubectl, curl and jq.
set -euo pipefail

NAMESPACE=openchoreo-observability-plane
SERVICE=openchoreo-observability-alertmanager
LOCAL_PORT=19093

kubectl port-forward -n "$NAMESPACE" "svc/$SERVICE" "$LOCAL_PORT:9093" >/dev/null 2>&1 &
pf=$!
trap 'kill "$pf" 2>/dev/null || true' EXIT
for _ in $(seq 1 20); do
  curl -sf "http://localhost:$LOCAL_PORT/-/ready" >/dev/null && break
  sleep 1
done

alert() {
  # $1: when the alert ends (RFC 3339). An end time in the past resolves it.
  jq -n --arg ends "$1" '[{
    labels: {
      alertname: "KalagunaTestAlert",
      severity: "warning",
      slo: "availability",
      environment: "test",
      project: "kalaguna",
      namespace: "openchoreo-observability-plane"
    },
    annotations: {
      summary: "Test alert from scripts/test-alert.sh. Nothing is wrong.",
      description: "Sent by hand to check that alerts reach Discord.",
      runbook_url: "https://github.com/OmiraNimsath/Kalaguna/blob/develop/docs/runbook.md#testing-the-alert-route",
      dashboard: "http://grafana.openchoreo.localhost:11080/d/kalaguna-slos"
    },
    endsAt: $ends
  }]' | curl -sf -X POST -H 'Content-Type: application/json' --data-binary @- \
    "http://localhost:$LOCAL_PORT/api/v2/alerts"
}

alert "$(date -u -d '+10 minutes' +%Y-%m-%dT%H:%M:%SZ)"
echo "Test alert sent. A 'Firing' message should arrive within about 30 s."
sleep 60
alert "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo "Test alert resolved. A 'Resolved' message follows within about 5 minutes."
