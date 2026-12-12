# 0003. OpenRiti's own Prometheus for the service's metrics

- Date: 2026-12-11
- Status: accepted

## Context

OpenRiti's observability plane already runs Prometheus, through the Prometheus Operator, for the CPU and memory charts in its portal. The service's request metrics need a Prometheus too.

## Decision

Use OpenRiti's Prometheus rather than running a second one. Kalaguna adds what it needs to that Prometheus: a ServiceMonitor, recording rules and, later, alert rules.

## Consequences

- One Prometheus, one place to look, and no second copy of the cluster's metrics using memory on a laptop.
- This is what a platform team would do: build on the platform instead of beside it.
- Kalaguna depends on how OpenRiti sets Prometheus up. Two things had to change: OpenRiti's network policy keeps Prometheus away from the metrics port ([0007](0007-a-trait-opens-the-metrics-port.md)), and it keeps 10 days of data where a 30-day SLO needs 30.
- Those changes have to be repeated after an OpenRiti upgrade, so they are kept in files with the commands that apply them.
