#!/usr/bin/env bash
# Prepares a new Ubuntu 24.04 EC2 instance for the Kalaguna proof, then runs
# scripts/setup.sh --install-openriti on it, the same setup the laptop uses.
# The instance's user data (user-data.sh.tftpl) runs this once, as root,
# after cloning the repository to /opt/kalaguna.
#
# It:
#   1. installs Docker Engine from Docker's own repository, jq and nginx
#   2. installs k3d, kubectl, Helm and k6 at the versions the laptop uses,
#      each checked against the SHA-256 its publisher lists
#   3. raises the inotify limit, as on the laptop (docs/day-1-test-run.md)
#   4. puts nginx on port 80 in front of production's gateway route
#   5. runs scripts/setup.sh --install-openriti, without a terminal, so the
#      Discord webhook is skipped and set afterwards (infra/aws/README.md)
#
# Everything it prints also goes to /var/log/kalaguna-setup.log. The last
# line says whether setup finished.
set -euo pipefail

K3D_VERSION=5.9.0
KUBECTL_VERSION=1.36.8
HELM_VERSION=3.22.2
K6_VERSION=2.4.0

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LOG=/var/log/kalaguna-setup.log

exec > >(tee -a "$LOG") 2>&1
export HOME=/root
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export DEBIAN_FRONTEND=noninteractive

step() { printf '\n==> %s\n' "$*"; }

# If anything stops the script early (set -e), say so in the log. GitHub
# Actions waits for a FINISHED or FAILED line; without one it would wait
# its full 85 minutes. The same trap removes the download folder.
tmp=""
reported=false
on_exit() {
  local code=$?
  [ -n "$tmp" ] && rm -rf "$tmp"
  if [ "$reported" != true ]; then
    step "KALAGUNA SETUP FAILED $(date -u +%Y-%m-%dT%H:%M:%SZ): bootstrap.sh stopped early with exit code $code. See above."
  fi
}
trap on_exit EXIT

# Ubuntu's own updates can hold the package locks for a while after boot,
# so apt-get waits for them and tries again instead of failing.
apt_get() {
  local attempt
  for attempt in 1 2 3 4 5 6 7 8 9 10; do
    apt-get -o DPkg::Lock::Timeout=600 -q "$@" && return 0
    echo "apt-get $1 failed (attempt $attempt of 10); trying again in 15 s"
    sleep 15
  done
  return 1
}

step "Bootstrap started $(date -u +%Y-%m-%dT%H:%M:%SZ) from $(git -C "$ROOT" rev-parse --short HEAD)"

# --- 1. Packages -------------------------------------------------------------
step "Installing Docker Engine, jq and nginx"
apt_get update
apt_get install -y ca-certificates curl jq nginx
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
chmod a+r /etc/apt/keyrings/docker.asc
codename="$(. /etc/os-release && echo "$VERSION_CODENAME")"
echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $codename stable" \
  > /etc/apt/sources.list.d/docker.list
apt_get update
apt_get install -y docker-ce docker-ce-cli containerd.io
systemctl enable --now docker
docker version --format 'Docker Engine {{.Server.Version}}'

# --- 2. Tools ----------------------------------------------------------------
step "Installing k3d $K3D_VERSION, kubectl $KUBECTL_VERSION, Helm $HELM_VERSION and k6 $K6_VERSION"
tmp="$(mktemp -d)"
cd "$tmp"

base="https://github.com/k3d-io/k3d/releases/download/v${K3D_VERSION}"
curl -fsSLO "$base/k3d-linux-amd64"
curl -fsSLO "$base/checksums.txt"
echo "$(awk '$2 == "_dist/k3d-linux-amd64" {print $1}' checksums.txt)  k3d-linux-amd64" | sha256sum -c -
install k3d-linux-amd64 /usr/local/bin/k3d

base="https://dl.k8s.io/release/v${KUBECTL_VERSION}/bin/linux/amd64"
curl -fsSLO "$base/kubectl"
echo "$(curl -fsSL "$base/kubectl.sha256")  kubectl" | sha256sum -c -
install kubectl /usr/local/bin/kubectl

name="helm-v${HELM_VERSION}-linux-amd64.tar.gz"
curl -fsSLO "https://get.helm.sh/$name"
curl -fsSLO "https://get.helm.sh/$name.sha256sum"
sha256sum -c "$name.sha256sum"
tar xzf "$name" linux-amd64/helm
install linux-amd64/helm /usr/local/bin/helm

base="https://github.com/grafana/k6/releases/download/v${K6_VERSION}"
name="k6-v${K6_VERSION}-linux-amd64"
curl -fsSLO "$base/$name.tar.gz"
curl -fsSLO "$base/k6-v${K6_VERSION}-checksums.txt"
grep " $name.tar.gz\$" "k6-v${K6_VERSION}-checksums.txt" | sha256sum -c -
tar xzf "$name.tar.gz" "$name/k6"
install "$name/k6" /usr/local/bin/k6

cd /
# sed -n 1p, not head -1: head stops reading after one line, and a tool
# that then writes a second line gets "broken pipe", which set -e and
# pipefail turn into the end of the script.
k3d version | sed -n 1p
kubectl version --client | sed -n 1p
helm version --short
k6 version | sed -n 1p

# --- 3. Kernel settings ------------------------------------------------------
step "Raising the inotify instance limit to 512"
cat > /etc/sysctl.d/99-kalaguna-k3d.conf <<'EOF'
# Many of OpenRiti's pods watch files. Ubuntu's default of 128 inotify
# instances per user is too few for them.
fs.inotify.max_user_instances = 512
EOF
sysctl --system >/dev/null

# --- 4. nginx ----------------------------------------------------------------
step "Putting nginx on port 80 in front of production"
cat > /etc/nginx/sites-available/kalaguna <<'EOF'
# The security group lets in port 80 only. nginx passes /forecast-api-api/
# to OpenRiti's data-plane gateway with production's host name, so
# production is the only environment reachable from outside. Development,
# staging, the portal and Grafana stay behind Session Manager.
limit_req_zone $binary_remote_addr zone=kalaguna_api:10m rate=20r/s;

server {
    listen 80 default_server;
    server_name _;
    server_tokens off;

    location = / {
        return 302 /forecast-api-api/districts;
    }

    location /forecast-api-api/ {
        limit_req zone=kalaguna_api burst=40 nodelay;
        limit_req_status 429;
        proxy_pass http://127.0.0.1:19080;
        # nginx speaks HTTP/1.0 to upstreams by default, which OpenRiti's
        # gateway (Envoy) refuses with "426 Upgrade Required".
        proxy_http_version 1.1;
        proxy_set_header Connection "";
        proxy_set_header Host production-default.openchoreoapis.localhost;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_read_timeout 30s;
    }

    location / {
        return 404;
    }
}
EOF
rm -f /etc/nginx/sites-enabled/default
ln -sf /etc/nginx/sites-available/kalaguna /etc/nginx/sites-enabled/kalaguna
nginx -t
systemctl reload nginx

# --- 5. Kalaguna ---------------------------------------------------------------
# On the laptop, OpenRiti's install took about 11 minutes and the rest of
# the setup about 20.
step "Running scripts/setup.sh --install-openriti"
cd "$ROOT"
status=0
scripts/setup.sh --install-openriti </dev/null || status=$?

code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 http://127.0.0.1/forecast-api-api/districts || true)"
step "Public API through nginx: HTTP $code"

reported=true
if [ "$status" -eq 0 ] && [ "$code" = 200 ]; then
  step "KALAGUNA SETUP FINISHED $(date -u +%Y-%m-%dT%H:%M:%SZ)"
else
  step "KALAGUNA SETUP FAILED $(date -u +%Y-%m-%dT%H:%M:%SZ): setup exited $status, public API HTTP $code. See above."
  exit 1
fi
