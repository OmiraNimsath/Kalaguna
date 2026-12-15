# 0009. Grafana in its own namespace, beside OpenRiti

- Date: 2026-12-12
- Status: accepted

## Context

OpenRiti's portal shows CPU, memory, logs and traces, but no request rates, response times or SLOs. Kalaguna needs dashboards for those, kept as code, over OpenRiti's Prometheus ([0003](0003-openriti-s-own-prometheus.md)).

OpenRiti's observability namespace has a NetworkPolicy that admits only pods from inside that namespace. The Grafana Helm chart has moved from `grafana/helm-charts`, where it is now marked deprecated, to `grafana-community/helm-charts`. Its newest release, 15.0.0, stops passing Grafana's admin credentials to the dashboard sidecar, which sent them with every request it made.

## Decision

- Install Grafana with `grafana-community/grafana` 15.0.0 in its own namespace, `grafana`, not inside OpenRiti's.
- Add one NetworkPolicy in OpenRiti's observability namespace that admits Grafana's pods to the Prometheus pods on port 9090, and nothing else.
- Provision Prometheus as the only data source, with a fixed uid, so dashboards can refer to it.
- Keep the dashboards as JSON in Git. A script loads them into one ConfigMap that the chart's sidecar reads, and Grafana shows them read-only. CI checks each file.
- Serve Grafana through OpenRiti's observability-plane gateway at `grafana.openchoreo.localhost:11080`, with an HTTPRoute the chart creates.
- Generate the admin password into a Kubernetes Secret at setup time.

## Consequences

- Grafana can be upgraded or removed without touching OpenRiti, and OpenRiti's namespaces hold nothing of Kalaguna's except two narrow objects: this policy and the ServiceMonitor.
- No port-forward is needed to open Grafana, and on AWS it goes through the same Systems Manager port forwarding as the portal.
- A dashboard changed in the UI cannot be saved, so every change goes through a pull request.
- The image is about 500 MB, so the first install takes a while on a home connection.
- One more object in OpenRiti's namespace to reapply after an OpenRiti reinstall; it is listed in [platform/openriti/README.md](../../platform/openriti/README.md).
