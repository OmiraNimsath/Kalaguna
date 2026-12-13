#!/usr/bin/env bash
# Deletes the k3d cluster, and with it OpenRiti, Kalaguna and all their data:
# Prometheus history, Grafana, the build cache, releases and Secrets,
# including the Discord webhook.
#
#   scripts/teardown.sh          # asks you to type the cluster name first
#   scripts/teardown.sh --yes    # no question, for automation
#
# Nothing outside the cluster is touched: this repository, Docker images
# outside the cluster, WSL's settings and other kubeconfig contexts stay as
# they are. scripts/setup.sh --install-openriti builds everything again.
#
# Needs k3d.
set -euo pipefail

CLUSTER=openchoreo

confirm=true
case "${1:-}" in
  --yes) confirm=false ;;
  "") ;;
  *) echo "usage: $0 [--yes]" >&2; exit 2 ;;
esac

command -v k3d >/dev/null || { echo "teardown: k3d is not installed" >&2; exit 1; }

if ! k3d cluster get "$CLUSTER" >/dev/null 2>&1; then
  echo "There is no k3d cluster '$CLUSTER'. Nothing to delete."
  exit 0
fi

if [ "$confirm" = true ]; then
  [ -t 0 ] || { echo "teardown: no terminal to confirm on; pass --yes to delete without asking" >&2; exit 1; }
  cat <<EOF
This deletes the k3d cluster '$CLUSTER' with everything in it: OpenRiti,
Kalaguna's releases, 30 days of Prometheus history, Grafana, the build cache
and every Secret, including the Discord webhook. It cannot be undone.
EOF
  read -r -p "Type the cluster name to delete it: " answer
  if [ "$answer" != "$CLUSTER" ]; then
    echo "Not deleted."
    exit 1
  fi
fi

k3d cluster delete "$CLUSTER"
echo "Deleted. scripts/setup.sh --install-openriti sets everything up again."
