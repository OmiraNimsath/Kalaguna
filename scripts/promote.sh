#!/usr/bin/env bash
# Promotes forecast-api to the next environment in OpenRiti's pipeline.
#
#   scripts/promote.sh staging       # development -> staging
#   scripts/promote.sh production    # staging -> production
#
# A promotion deploys the exact release (image and config snapshot) that is
# running in the previous environment, with the target environment's own
# settings from platform/openriti/environments/. Nothing is rebuilt.
#
# Needs kubectl (pointed at the OpenRiti cluster) and jq.
set -euo pipefail

COMPONENT=forecast-api
NAMESPACE=default
ENV_DIR="$(cd "$(dirname "$0")/.." && pwd)/platform/openriti/environments"
TIMEOUT_SECONDS=300

target="${1:-}"
case "$target" in
  staging)    source_env=development ;;
  production) source_env=staging ;;
  *)
    echo "usage: $0 staging|production" >&2
    exit 2
    ;;
esac

binding_json() {
  kubectl get releasebinding "${COMPONENT}-$1" -n "$NAMESPACE" -o json 2>/dev/null
}

# Ready only counts when OpenRiti has seen the binding's current spec.
# Otherwise a re-promotion would read the previous release's Ready=True
# and report success before anything rolled out.
ready_status() {
  jq -r '.metadata.generation as $g
    | [.status.conditions[]? | select(.type == "Ready" and .observedGeneration == $g)][0].status
    // "Unknown"'
}

source_binding="$(binding_json "$source_env")" || {
  echo "No ${COMPONENT} release binding in ${source_env}." >&2
  exit 1
}
release="$(jq -r '.spec.releaseName // empty' <<<"$source_binding")"
if [ -z "$release" ]; then
  echo "${source_env} has no release to promote." >&2
  exit 1
fi
if [ "$(ready_status <<<"$source_binding")" != "True" ]; then
  echo "${source_env} is not ready, so its release is not promoted." >&2
  exit 1
fi

echo "Promoting ${release}: ${source_env} -> ${target}"
kubectl create --dry-run=client -o json -f "${ENV_DIR}/${target}.yaml" |
  jq --arg release "$release" '.spec.releaseName = $release' |
  kubectl apply -f -

deadline=$((SECONDS + TIMEOUT_SECONDS))

# Waits until OpenRiti reports the target Ready for its current spec.
wait_until_ready() {
  while :; do
    status="$(binding_json "$target" | ready_status || true)"
    [ "$status" = "True" ] && return 0
    if [ "$SECONDS" -ge "$deadline" ]; then
      echo "${target} was not ready after ${TIMEOUT_SECONDS}s. Conditions:" >&2
      binding_json "$target" |
        jq -r '.status.conditions[]? | "  \(.type)=\(.status) \(.reason): \(.message)"' >&2
      exit 1
    fi
    sleep 5
  done
}

wait_until_ready

# OpenRiti can report Ready while the Deployment still describes the old
# pods, so also wait for Kubernetes to finish replacing them.
read -r deploy_ns deploy_name <<<"$(
  kubectl get deployment -A \
    -l "openchoreo.dev/component=${COMPONENT},openchoreo.dev/environment=${target}" \
    -o jsonpath='{.items[0].metadata.namespace} {.items[0].metadata.name}'
)"
if [ -z "${deploy_name:-}" ]; then
  echo "${target}: no ${COMPONENT} Deployment found." >&2
  exit 1
fi
remaining=$((deadline - SECONDS))
[ "$remaining" -gt 0 ] || remaining=1
if ! kubectl rollout status "deployment/${deploy_name}" -n "$deploy_ns" \
     --timeout="${remaining}s" >/dev/null; then
  echo "${target}: the rollout did not finish within ${TIMEOUT_SECONDS}s." >&2
  exit 1
fi

# While it notices the rollout, OpenRiti briefly reports the binding not
# ready, then Ready again. Waiting for that keeps the next promotion, which
# checks this environment, from starting in the gap.
sleep 5
wait_until_ready
echo "${target} is ready on ${release}."
