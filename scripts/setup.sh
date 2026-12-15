#!/usr/bin/env bash
# Sets up Kalaguna on OpenRiti, either on top of an existing OpenRiti install
# or from nothing.
#
#   scripts/setup.sh                     # OpenRiti is already installed
#   scripts/setup.sh --install-openriti  # create the k3d cluster and install
#                                        # OpenRiti v1.3.4 first
#
# In order, it:
#   1. checks the tools it needs
#   2. with --install-openriti and no cluster yet, runs OpenRiti's own k3d
#      installer, pinned to v1.3.4 and checked against a known SHA-256
#   3. applies Kalaguna's changes to OpenRiti's install
#      (platform/openriti/README.md): CPU and memory fixes, Prometheus
#      retention, the build cache, and the trait the service type must allow
#   4. creates the kalaguna project, the prometheus-scrape trait and the
#      forecast-api component, and builds forecast-api if it was never built
#   5. adds the ServiceMonitor, the SLO rules and alerts, and the Discord route
#   6. installs Grafana and loads its dashboards
#   7. on a first setup only, deploys the drill tools to staging and promotes
#      forecast-api to staging and then production
#   8. checks every environment answers, and prints the URLs
#
# Safe to run again: each step checks first or converges to the same state.
# A re-run never promotes. Releases already in staging or production stay as
# they are; scripts/promote.sh moves a release on.
#
# Secrets are made here and never stored in Git. Grafana's admin password is
# generated. The Discord webhook URL is asked for, without echoing it, if it
# is not set yet. Press Enter to skip; without a terminal it is skipped, and
# the command to set it later is printed.
#
# Needs docker, k3d, kubectl, helm, jq and curl. On a laptop, about 20
# minutes on a new cluster, after OpenRiti's own install (about 11 minutes).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
P="$ROOT/platform"
CLUSTER=openchoreo
OPENRITI_VERSION=1.3.4
INSTALLER_URL="https://raw.githubusercontent.com/openchoreo/openchoreo/v${OPENRITI_VERSION}/install/k3d/k3d-install.sh"
INSTALLER_SHA256=0e5f42a123c7df8d01c050b467bf81a43c96fba8a548d39693b5c0385766f7af
BUILD_CACHE_BASE="https://raw.githubusercontent.com/openchoreo/openchoreo/v${OPENRITI_VERSION}/install/k3d/build-cache"
OBS=openchoreo-observability-plane

install_openriti=false
case "${1:-}" in
  --install-openriti) install_openriti=true ;;
  "") ;;
  -h|--help) sed -n '2,35p' "$0"; exit 0 ;;
  *) echo "usage: $0 [--install-openriti]" >&2; exit 2 ;;
esac

step() { printf '\n==> %s\n' "$*"; }
info() { printf '    %s\n' "$*"; }
warn() { printf '    WARNING: %s\n' "$*" >&2; }
die() { printf 'setup: %s\n' "$*" >&2; exit 1; }

# Runs a command and shows its output only if it fails. Helm prints chart
# pulls on stderr, which would bury the steps above.
quiet() {
  local out
  if ! out="$("$@" 2>&1)"; then
    printf '%s\n' "$out" >&2
    return 1
  fi
}

# wait_for_condition <kind> <name> <condition> <seconds>: waits until the
# condition of a resource in namespace default is True, or gives up.
wait_for_condition() {
  local kind="$1" name="$2" condition="$3" timeout="$4" status=""
  for _ in $(seq 1 $(( timeout / 5 ))); do
    status="$(kubectl get "$kind" "$name" -n default \
      -o jsonpath="{.status.conditions[?(@.type==\"$condition\")].status}" 2>/dev/null || true)"
    [ "$status" = True ] && return 0
    sleep 5
  done
  return 1
}

release_of() {
  kubectl get releasebinding "$1" -n default -o jsonpath='{.spec.releaseName}' 2>/dev/null || true
}

# --- 1. Tools --------------------------------------------------------------
step "Checking tools"
for tool in docker k3d kubectl helm jq curl; do
  command -v "$tool" >/dev/null || die "$tool is not installed (see section 11 of PROJECT_PLAN.md)"
done
if [ -r /proc/sys/fs/inotify/max_user_instances ] &&
   [ "$(cat /proc/sys/fs/inotify/max_user_instances)" -lt 512 ]; then
  warn "fs.inotify.max_user_instances is below 512; pods that watch files may fail (docs/day-1-test-run.md)"
fi
info "docker, k3d, kubectl, helm, jq and curl found"

# --- 2. OpenRiti -----------------------------------------------------------
if k3d cluster get "$CLUSTER" >/dev/null 2>&1; then
  step "Using the existing k3d cluster '$CLUSTER'"
else
  [ "$install_openriti" = true ] ||
    die "there is no k3d cluster '$CLUSTER'. Run '$0 --install-openriti' to create it and install OpenRiti $OPENRITI_VERSION."
  step "Installing OpenRiti $OPENRITI_VERSION with its build and observability planes (about 2.8 GB to download)"
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  curl -fsSL -o "$tmp/k3d-install.sh" "$INSTALLER_URL"
  echo "$INSTALLER_SHA256  $tmp/k3d-install.sh" | sha256sum -c --quiet - ||
    die "OpenRiti's installer does not match the expected SHA-256; not running it"
  bash "$tmp/k3d-install.sh" --version "$OPENRITI_VERSION" --with-build --with-observability
fi
kubectl config use-context "k3d-$CLUSTER" >/dev/null
kubectl get namespace openchoreo-control-plane "$OBS" openchoreo-workflow-plane >/dev/null ||
  die "OpenRiti's control, observability or workflow plane is missing; install with --with-build --with-observability"

# --- 3. Kalaguna's changes to OpenRiti's install ---------------------------
step "Applying Kalaguna's changes to OpenRiti's install"
quiet helm upgrade thunder oci://ghcr.io/thunder-id/helm-charts/thunderid --version 1.0.1 \
  -n thunder --reuse-values -f "$P/openriti/thunder/values-resources.yaml" --wait --timeout 10m
info "thunder: CPU limit 1"
quiet helm upgrade observability-metrics-prometheus \
  oci://ghcr.io/openchoreo/helm-charts/observability-metrics-prometheus --version 0.8.0 \
  -n "$OBS" --reuse-values -f "$P/openriti/observability/values-metrics-prometheus.yaml" \
  --wait --timeout 15m
info "Prometheus: 35 days of retention, operator limits, restart metrics, k3s internals dropped"
quiet helm upgrade observability-traces-opensearch \
  oci://ghcr.io/openchoreo/helm-charts/observability-tracing-opensearch --version 0.8.0 \
  -n "$OBS" --reuse-values -f "$P/openriti/observability/values-traces-opensearch.yaml" \
  --wait --timeout 10m
info "OpenTelemetry collector: CPU limit 500m"
quiet helm upgrade observability-logs-opensearch \
  oci://ghcr.io/openchoreo/helm-charts/observability-logs-opensearch --version 0.7.0 \
  -n "$OBS" --reuse-values -f "$P/openriti/observability/values-logs-opensearch.yaml" \
  --wait --timeout 10m
info "OpenSearch: reserves 250m CPU instead of a whole CPU"

helm repo add project-zot http://zotregistry.dev/helm-charts/ >/dev/null 2>&1 || true
quiet helm repo update project-zot
quiet helm upgrade --install build-cache project-zot/zot --version 0.1.117 \
  -n openchoreo-workflow-plane -f "$P/openriti/build-cache/values-zot.yaml" --wait --timeout 10m
for t in containerfile-build paketo-buildpacks-build gcp-buildpacks-build; do
  kubectl apply -f "$BUILD_CACHE_BASE/workflow-templates/$t.yaml" >/dev/null
done
kubectl apply -f "$P/openriti/build-cache/ballerina-buildpack-build.yaml" >/dev/null
for w in dockerfile-builder paketo-buildpacks-builder gcp-buildpacks-builder ballerina-buildpack-builder; do
  kubectl get clusterworkflow "$w" -o json |
    jq --rawfile conf "$P/openriti/build-cache/mirrors.conf" -f "$P/openriti/build-cache/patch-workflow.jq" |
    kubectl apply -f - >/dev/null
done
info "build cache: Zot, cache-enabled build templates, workflows patched"

# --- 4. Kalaguna on OpenRiti -----------------------------------------------
step "Creating the kalaguna project and the forecast-api component"
kubectl apply -f "$P/openriti/project.yaml" >/dev/null
kubectl apply -f "$P/openriti/traits/prometheus-scrape.yaml" >/dev/null
kubectl get clustercomponenttype service -o json |
  jq '.spec.allowedTraits |= ((. + [{"kind":"ClusterTrait","name":"prometheus-scrape"}]) | unique_by(.kind + "/" + .name))' |
  kubectl replace -f - >/dev/null
kubectl apply -f "$P/openriti/component.yaml" >/dev/null
kubectl apply -f "$P/openriti/environments/development.yaml" >/dev/null
info "project, trait, component and development settings applied"

releases="$(kubectl get componentreleases -n default -o json |
  jq '[.items[] | select(.spec.owner.componentName == "forecast-api")] | length')"
if [ "$releases" -eq 0 ]; then
  run="forecast-api-setup-$(date -u +%Y%m%d%H%M%S)"
  step "Building forecast-api from develop ($run, about 5 to 15 minutes)"
  # The build uses the component's own workflow settings, so they are not
  # repeated here.
  kubectl get component forecast-api -n default -o json |
    jq --arg name "$run" '{apiVersion: "openchoreo.dev/v1alpha1", kind: "WorkflowRun",
      metadata: {name: $name, namespace: "default",
        labels: {"openchoreo.dev/project": "kalaguna", "openchoreo.dev/component": "forecast-api"}},
      spec: {workflow: .spec.workflow}}' |
    kubectl apply -f - >/dev/null
  wait_for_condition workflowrun "$run" WorkflowCompleted 2400 || die "build $run did not finish within 40 minutes"
  [ "$(kubectl get workflowrun "$run" -n default \
      -o jsonpath='{.status.conditions[?(@.type=="WorkflowSucceeded")].status}')" = True ] ||
    die "build $run failed; see the Argo UI at http://localhost:10081"
  info "built"
else
  info "forecast-api has $releases release(s); no build needed"
fi
wait_for_condition releasebinding forecast-api-development Ready 600 ||
  die "forecast-api did not become ready in development"
info "development runs $(release_of forecast-api-development)"

# --- 5. Metrics, SLOs and alerts -------------------------------------------
step "Adding the ServiceMonitor, SLO rules, alerts and the Discord route"
kubectl apply -f "$P/prometheus/servicemonitor-forecast-api.yaml" >/dev/null
kubectl apply -f "$P/prometheus/rules/" >/dev/null
kubectl apply -f "$P/prometheus/alertmanagerconfig-discord.yaml" >/dev/null
discord="set"
if ! kubectl get secret kalaguna-discord-webhook -n "$OBS" >/dev/null 2>&1; then
  url=""
  if [ -t 0 ]; then
    read -rs -p "    Discord webhook URL for alerts (input hidden; Enter to skip): " url
    echo
  fi
  if [ -n "$url" ]; then
    # Passed on stdin, so the URL never appears in a process list.
    printf '%s' "$url" |
      kubectl create secret generic kalaguna-discord-webhook -n "$OBS" \
        --from-file=url=/dev/stdin --dry-run=client -o yaml | kubectl apply -f - >/dev/null
    info "Discord webhook stored in Secret kalaguna-discord-webhook"
  else
    discord=missing
    warn "no Discord webhook set; alerts are not delivered until it is (docs/runbook.md#setting-the-discord-webhook)"
  fi
  unset url
fi
info "rules and alerts applied"

# --- 6. Grafana ------------------------------------------------------------
step "Installing Grafana and its dashboards"
helm repo add grafana-community https://grafana-community.github.io/helm-charts >/dev/null 2>&1 || true
quiet helm repo update grafana-community
kubectl create namespace grafana --dry-run=client -o yaml | kubectl apply -f - >/dev/null
if ! kubectl get secret grafana-admin -n grafana >/dev/null 2>&1; then
  # cut, not head, so no command in the pipe is cut off early (pipefail).
  pw="$(head -c 64 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | cut -c1-24)"
  printf '%s' "$pw" |
    kubectl create secret generic grafana-admin -n grafana \
      --from-literal=admin-user=admin --from-file=admin-password=/dev/stdin >/dev/null
  unset pw
  info "admin password generated into Secret grafana/grafana-admin"
fi
kubectl apply -f "$P/grafana/networkpolicy-prometheus-from-grafana.yaml" >/dev/null
quiet helm upgrade --install grafana grafana-community/grafana --version 15.0.0 \
  -n grafana -f "$P/grafana/values.yaml" --wait --timeout 15m
"$ROOT/scripts/load-dashboards.sh" >/dev/null
info "Grafana 13.4.0 with the four Kalaguna dashboards"

# --- 7. Staging and production (first setup only) --------------------------
if [ -z "$(release_of toxiproxy-staging)" ]; then
  step "Deploying the drill tools to staging"
  "$ROOT/scripts/deploy-drill-tools.sh"
else
  info "drill tools already in staging"
fi
for env in staging production; do
  if [ -z "$(release_of "forecast-api-$env")" ]; then
    step "Promoting forecast-api to $env"
    "$ROOT/scripts/promote.sh" "$env"
  else
    info "$env runs $(release_of "forecast-api-$env"); left as it is"
  fi
done

# --- 8. Check and print ----------------------------------------------------
step "Checking each environment"
failed=0
for env in development staging production; do
  url="http://$env-default.openchoreoapis.localhost:19080/forecast-api-api/districts"
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 --resolve "$env-default.openchoreoapis.localhost:19080:127.0.0.1" "$url" || true)"
  if [ "$code" = 200 ]; then info "$env: answering"; else warn "$env: HTTP $code from $url"; failed=1; fi
done

cat <<EOF

Kalaguna is set up.

  OpenRiti portal  http://openchoreo.localhost:8080
                   (OpenRiti's documented default login: admin@openchoreo.dev / Admin@123)
  Grafana          http://grafana.openchoreo.localhost:11080
                   user admin; password:
                   kubectl get secret grafana-admin -n grafana -o jsonpath='{.data.admin-password}' | base64 -d; echo
  API              http://production-default.openchoreoapis.localhost:19080/forecast-api-api/weather/colombo
                   (staging-default... and development-default... for the other environments)
  Argo Workflows   http://localhost:10081 (builds)
  Discord alerts   $discord

Next: scripts/load-test.sh steady, or a failure drill (docs/drills/).
EOF
exit "$failed"
