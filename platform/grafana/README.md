# grafana

Grafana for Kalaguna: dashboards over OpenRiti's Prometheus, kept as code.

Open it at **http://grafana.openchoreo.localhost:11080**, through OpenRiti's observability-plane gateway, which k3d already maps to that port. Sign in as `admin`; the password is in a Kubernetes Secret:

```bash
kubectl get secret grafana-admin -n grafana -o jsonpath='{.data.admin-password}' | base64 -d; echo
```

## Files

| File | What it is |
|---|---|
| `values.yaml` | Helm values for chart `grafana-community/grafana` 15.0.0 (Grafana 13.4.0) |
| `networkpolicy-prometheus-from-grafana.yaml` | Lets Grafana's pods reach Prometheus on port 9090 |
| `dashboards/*.json` | The four dashboards, loaded read-only into the **Kalaguna** folder |

## Install

```bash
helm repo add grafana-community https://grafana-community.github.io/helm-charts

kubectl create namespace grafana
kubectl create secret generic grafana-admin -n grafana \
  --from-literal=admin-user=admin \
  --from-literal=admin-password="$(head -c 24 /dev/urandom | base64 | tr -d '/+=' | cut -c1-24)"

kubectl apply -f networkpolicy-prometheus-from-grafana.yaml
helm upgrade --install grafana grafana-community/grafana --version 15.0.0 \
  -n grafana -f values.yaml --timeout 15m
scripts/load-dashboards.sh   # from the repository root
```

The first install downloads about 500 MB of images; at a few hundred KB/s it took over 10 minutes, so the timeout is generous.

The chart moved from `grafana/helm-charts`, where it is now marked deprecated, to `grafana-community/helm-charts`. Version 15.0.0 stops passing Grafana's admin credentials to the dashboard sidecar, which sent them with every request it made.

## How it fits together

- **Data source:** OpenRiti's Prometheus, at `prometheus-operated.openchoreo-observability-plane:9090`, provisioned with uid `prometheus`. Its namespace admits only pods from inside it, so the NetworkPolicy here opens one path: Grafana's pods, to the Prometheus pods, on port 9090.
- **Address:** the chart creates an HTTPRoute on OpenRiti's observability-plane gateway (port 11080), next to the portal on 8080 and the API on 19080. Browsers resolve `*.localhost` to the local machine.
- **Dashboards as code:** `scripts/load-dashboards.sh` puts the JSON files in one ConfigMap labelled for the dashboard sidecar, which loads them within a minute. They are read-only in Grafana: a change is a pull request to the JSON. `scripts/check-dashboards.sh`, run in CI, checks every file.
- **Admin password:** generated into the `grafana-admin` Secret at setup, never stored in Git.

## Dashboards

Every dashboard has an **Environment** selector (production by default) and links to the others.

| Dashboard | Shows |
|---|---|
| **Service overview** | Requests per second by route, responses by status class, p50/p95/p99 response time, 5xx share; and request rate and 5xx share for all environments side by side |
| **SLOs** | Availability and latency over 30 days against their targets, error budget left, burn rates over 5 min, 30 min, 1 h and 6 h with the alert thresholds, and a short guide to reading them |
| **Upstream** | Calls to Open-Meteo by outcome, failure share, retries, response time per attempt, circuit breaker state per pod, cache hit ratio and stale responses |
| **Resources** | CPU and memory per pod against requests and limits, CPU throttling, and container restarts |

The SLO numbers come from the recording rules in [`platform/prometheus/`](../prometheus/), so the dashboards and the alerts share one definition. Request metrics leave out health checks.

Colours are fixed per series (2xx, 4xx and 5xx, each environment, each upstream outcome always get the same colour), taken from a palette checked for colour-blind readers. Status colours (green, amber, red) appear only where a value is good or bad against a target, and always with a label. Dashed lines are thresholds or limits, never data.
