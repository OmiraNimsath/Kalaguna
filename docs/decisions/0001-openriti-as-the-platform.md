# 0001. OpenRiti as the platform

- Date: 2026-12-11
- Status: accepted

## Context

The project is about running a service the way a platform team would: built from Git, deployed to Kubernetes, and promoted from development to staging to production. That needs an internal developer platform. Hosted platforms with a free trial stop working when the trial ends, and with them the evidence that the project worked.

OpenRiti (formerly OpenChoreo) is open source, a CNCF Sandbox project from Choreo Labs, and runs on any Kubernetes cluster, including k3d on one machine. Its portal shows each component's CPU, memory and network use, logs and traces, but not request rate, errors, response times or SLOs.

## Decision

Use OpenRiti v1.3.4, the current default in its docs, installed on k3d with the build and observability planes. One project, `kalaguna`, with one service component, `forecast-api`, and the default pipeline of development, staging and production.

## Consequences

- Everything runs locally and stays reproducible, at no cost.
- The gap OpenRiti leaves, request-level metrics and SLOs, is exactly what the project adds, using the platform's own Prometheus.
- v1.3.x still says `openchoreo` in its commands, Helm charts and hostnames, since the rename lands in v1.4.0.
- OpenRiti's docs do not cover WSL, and its k3d install needed fixes on a laptop. Those are written up in [docs/day-1-test-run.md](../day-1-test-run.md) and [platform/openriti/README.md](../../platform/openriti/README.md).
