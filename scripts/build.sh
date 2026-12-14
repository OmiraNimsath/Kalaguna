#!/usr/bin/env bash
# Builds forecast-api from develop on the OpenRiti cluster, and waits until
# development runs what it built.
#
#   scripts/build.sh
#
# It starts a WorkflowRun from the component's own workflow settings, the
# same way scripts/setup.sh starts the first build (docs/runbook.md,
# "Building a new version"), then waits:
#   1. for the build to finish, up to 40 minutes
#   2. for OpenRiti to deploy the new release to development (the component
#      has autoDeploy), up to 10 minutes
#
# Staging and production are not touched; scripts/promote.sh moves the
# release on. On a laptop, start a build only when the cluster is calm
# (docs/runbook.md).
#
# Needs kubectl, pointed at the OpenRiti cluster, and jq.
set -euo pipefail

NAMESPACE=default
BINDING=forecast-api-development

release_of() {
  kubectl get releasebinding "$BINDING" -n "$NAMESPACE" -o jsonpath='{.spec.releaseName}' 2>/dev/null || true
}

# Ready only counts when OpenRiti has seen the binding's current spec, as in
# scripts/promote.sh.
ready_status() {
  kubectl get releasebinding "$BINDING" -n "$NAMESPACE" -o json 2>/dev/null |
    jq -r '.metadata.generation as $g
      | [.status.conditions[]? | select(.type == "Ready" and .observedGeneration == $g)][0].status
      // "Unknown"' || echo Unknown
}

before="$(release_of)"
run="forecast-api-$(date -u +%Y%m%d%H%M%S)"
echo "Starting build $run from develop. Development runs ${before:-no release yet}."

kubectl get component forecast-api -n "$NAMESPACE" -o json |
  jq --arg name "$run" '{apiVersion: "openchoreo.dev/v1alpha1", kind: "WorkflowRun",
    metadata: {name: $name, namespace: "default",
      labels: {"openchoreo.dev/project": "kalaguna", "openchoreo.dev/component": "forecast-api"}},
    spec: {workflow: .spec.workflow}}' |
  kubectl apply -f - >/dev/null

if ! kubectl wait workflowrun "$run" -n "$NAMESPACE" \
     --for=condition=WorkflowCompleted --timeout=40m >/dev/null; then
  echo "Build $run did not finish within 40 minutes; see Argo Workflows (port 10081)." >&2
  exit 1
fi
succeeded="$(kubectl get workflowrun "$run" -n "$NAMESPACE" \
  -o jsonpath='{.status.conditions[?(@.type=="WorkflowSucceeded")].status}')"
if [ "$succeeded" != True ]; then
  echo "Build $run failed; see Argo Workflows (port 10081)." >&2
  exit 1
fi
echo "Build $run succeeded."

# A build of a commit that changed nothing the release covers gives the same
# release, so development may legitimately stay where it is.
deadline=$((SECONDS + 600))
while :; do
  now="$(release_of)"
  if [ "$now" != "$before" ] && [ "$(ready_status)" = True ]; then
    echo "Development is ready on $now."
    exit 0
  fi
  if [ "$SECONDS" -ge "$deadline" ]; then
    if [ "$now" = "$before" ]; then
      echo "Development still runs $now: the build produced no new release."
      exit 0
    fi
    echo "Development moved to $now but was not ready within 10 minutes." >&2
    exit 1
  fi
  sleep 10
done
