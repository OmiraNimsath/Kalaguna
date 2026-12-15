#!/usr/bin/env bash
# Checks and unit-tests the Prometheus rules in platform/prometheus/ with
# promtool, the same way CI does.
#
#   scripts/test-rules.sh
#
# promtool comes with Prometheus. If it is not installed, the checks run in
# a short-lived pod on the cluster, using the image OpenRiti's Prometheus
# already runs, so nothing is downloaded.
#
# Needs jq, and yq or kubectl.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROMETHEUS_IMAGE=quay.io/prometheus/prometheus:v3.15.1-distroless
NAMESPACE=openchoreo-observability-plane

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# promtool reads plain rule files: take the spec out of each PrometheusRule.
# yq does this offline (CI has it); otherwise kubectl converts the YAML,
# which needs a cluster that knows the PrometheusRule kind.
spec_of() {
  if command -v yq >/dev/null; then
    yq -o=json '.spec' "$1"
  else
    kubectl create --dry-run=client -o json -f "$1" | jq .spec
  fi
}
for rule in "$ROOT"/platform/prometheus/rules/*.yaml; do
  name="$(basename "$rule" .yaml)"
  spec_of "$rule" > "$work/$name.rules.yaml"
done
cp "$ROOT"/platform/prometheus/tests/*.test.yaml "$work/"

checks=()
for f in "$work"/*.rules.yaml; do checks+=("check rules $(basename "$f")"); done
for f in "$work"/*.test.yaml; do checks+=("test rules $(basename "$f")"); done

if command -v promtool >/dev/null; then
  cd "$work"
  for c in "${checks[@]}"; do
    # shellcheck disable=SC2086
    promtool $c
  done
  exit 0
fi

pod=promtool-$$
kubectl create configmap "$pod" -n "$NAMESPACE" --from-file="$work" >/dev/null
cleanup() {
  kubectl delete pod "$pod" -n "$NAMESPACE" --ignore-not-found --wait=false >/dev/null
  kubectl delete configmap "$pod" -n "$NAMESPACE" --ignore-not-found >/dev/null
  rm -rf "$work"
}
trap cleanup EXIT

# The image has no shell, so each check runs as its own container, in order.
containers="$(
  i=0
  for c in "${checks[@]}"; do
    # shellcheck disable=SC2086
    set -- $c
    jq -cn --arg n "c$i" --arg img "$PROMETHEUS_IMAGE" --args \
      '{name: $n, image: $img, imagePullPolicy: "IfNotPresent", workingDir: "/work",
        command: ["promtool"], args: $ARGS.positional,
        volumeMounts: [{name: "work", mountPath: "/work"}]}' "$@"
    i=$((i + 1))
  done | jq -sc .
)"
jq -n --arg pod "$pod" --arg ns "$NAMESPACE" --argjson init "$containers" '{
  apiVersion: "v1", kind: "Pod",
  metadata: {name: $pod, namespace: $ns},
  spec: {
    restartPolicy: "Never",
    initContainers: $init[:-1],
    containers: $init[-1:],
    volumes: [{name: "work", configMap: {name: $pod}}]
  }
}' | kubectl apply -f - >/dev/null

phase=""
for _ in $(seq 1 60); do
  phase="$(kubectl get pod "$pod" -n "$NAMESPACE" -o jsonpath='{.status.phase}')"
  [ "$phase" = Succeeded ] || [ "$phase" = Failed ] && break
  sleep 2
done
for i in $(seq 0 $((${#checks[@]} - 1))); do
  echo "== promtool ${checks[$i]}"
  kubectl logs "$pod" -n "$NAMESPACE" -c "c$i" 2>/dev/null || echo "(did not run)"
done
[ "$phase" = Succeeded ]
