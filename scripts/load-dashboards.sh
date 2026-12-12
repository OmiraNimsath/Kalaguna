#!/usr/bin/env bash
# Loads the Grafana dashboards in platform/grafana/dashboards/ into the
# cluster.
#
#   scripts/load-dashboards.sh
#
# The dashboards become one ConfigMap in the grafana namespace, labelled for
# Grafana's dashboard sidecar, which picks up changes within a minute and puts
# them in the "Kalaguna" folder. Grafana shows them read-only: a change to a
# dashboard is a change to its JSON file here.
#
# Needs kubectl and jq.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NAMESPACE=grafana

kubectl create configmap kalaguna-dashboards -n "$NAMESPACE" \
  --from-file="$ROOT/platform/grafana/dashboards" --dry-run=client -o json |
  jq '.metadata.labels.grafana_dashboard = "1"
      | .metadata.labels["app.kubernetes.io/part-of"] = "kalaguna"
      | .metadata.annotations.grafana_folder = "Kalaguna"' |
  # Server-side apply: a client-side apply would copy all the JSON into an
  # annotation, which has a 256 KiB limit.
  kubectl apply --server-side --field-manager=kalaguna -f -
