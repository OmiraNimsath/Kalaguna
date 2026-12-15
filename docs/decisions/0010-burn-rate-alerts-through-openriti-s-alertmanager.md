# 0010. Burn-rate alerts as Prometheus rules, sent to Discord by OpenRiti's Alertmanager

- Date: 2026-12-13
- Status: accepted

## Context

The two SLOs need multi-window, multi-burn-rate alerts: a page when the 30-day budget burns 14.4 times too fast over 1 hour and 5 minutes, and a ticket at 6 times over 6 hours and 30 minutes. They have to reach Discord, and the webhook URL must never be in Git.

The plan left open whether the alerts would live in Grafana or in Prometheus. The day-1 test run found that OpenRiti's own alert rules have one window and one threshold, so they cannot express a multi-window alert. OpenRiti's observability plane already runs an Alertmanager (v0.34.1, which has a Discord receiver), and its Prometheus Operator picks up AlertmanagerConfig objects from every namespace.

## Decision

- The alerts are a PrometheusRule next to the SLO recording rules, built on the recorded burn rates, for staging and production only.
- Each burn-rate alert also needs at least one request a minute on average in its long window, so a single failure on an idle environment does not page.
- A fifth alert, `ForecastApiDown`, covers what the SLIs cannot see: no pod answering at all.
- One AlertmanagerConfig adds a route for `project="kalaguna"` to OpenRiti's Alertmanager, with a Discord receiver, and holds back a ticket while a page for the same SLO and environment fires.
- The webhook URL is read from the Secret `kalaguna-discord-webhook`, set by hand with a command that does not echo it.
- promtool tests cover the firing, clearing, environment and low-traffic cases, including the message text. `scripts/test-alert.sh` sends a test alert through the real route.

## Consequences

- One rule engine evaluates both the SLIs and the alerts, so they can never disagree, and both are tested in CI.
- No second Alertmanager and no Grafana alerting state to manage. Grafana shows firing alerts from Prometheus's `ALERTS` series.
- Kalaguna's route is added beside OpenRiti's own, with `continue`, so OpenRiti's alert handling is unchanged.
- The operator only lets a namespaced AlertmanagerConfig match alerts labelled with its own namespace, so every Kalaguna alert carries `namespace="openchoreo-observability-plane"`. That label describes where the rules live, not where the service runs.
- The plan's first idea, Grafana alerting with a Discord contact point, would have kept a second copy of every threshold outside the tested rules.
