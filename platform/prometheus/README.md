# prometheus

How `forecast-api`'s metrics get into OpenRiti's Prometheus, the rules that turn them into SLIs, and the alerts built on them.

| File | What it does |
|---|---|
| `servicemonitor-forecast-api.yaml` | Scrapes `forecast-api` on its `metrics` port in every environment, labels each target with its `environment`, and fixes two quirks of Ballerina's exporter |
| `rules/forecast-api-slos.yaml` | Recording rules for the two SLOs: error ratios, burn rates and the 30-day error budget, per environment |
| `rules/forecast-api-slo-alerts.yaml` | Burn-rate alerts (page and ticket for each SLO) and `ForecastApiDown`, for staging and production |
| `alertmanagerconfig-discord.yaml` | Routes Kalaguna's alerts from OpenRiti's Alertmanager to Discord |
| `tests/*.test.yaml` | promtool unit tests for the recording rules and the alerts |

Prometheus also has to be allowed to reach port 9797. That is done by the `prometheus-scrape` trait in [`platform/openriti/traits/`](../openriti/traits/).

## Apply

```bash
kubectl apply -f servicemonitor-forecast-api.yaml
kubectl apply -f rules/
kubectl apply -f alertmanagerconfig-discord.yaml
```

The Discord route also needs the Secret `kalaguna-discord-webhook`; [docs/runbook.md](../../docs/runbook.md#setting-the-discord-webhook) has the command to create it without the URL appearing on screen or in the shell history.

OpenRiti's Prometheus picks up ServiceMonitors and PrometheusRules from any namespace. Both live in `openchoreo-observability-plane`, next to OpenRiti's own.

## Metric names

Ballerina's Prometheus exporter adds `_value` to counter and gauge names and writes the histogram's top bucket as `le="_Inf"`. The ServiceMonitor renames `forecast_api_*` metrics back and sets `le="+Inf"`, so in Prometheus they are:

| Metric | Labels | What it counts |
|---|---|---|
| `forecast_api_requests_total` | `route`, `status_class` | Requests answered, by route and 2xx/3xx/4xx/5xx |
| `forecast_api_request_duration_seconds_bucket`, `_count`, `_sum` | `route`, `le` | Response-time histogram; buckets at 0.05, 0.1, 0.25, 0.5, 1, 2.5 and 5 s |
| `forecast_api_cache_requests_total` | `result` | Weather lookups answered from fresh cache (`hit`) or not (`miss`) |
| `forecast_api_upstream_calls_total` | `outcome` | Calls to Open-Meteo: success, timeout, server_error, client_error, circuit_open, connection_error, invalid_response |
| `forecast_api_stale_responses_total` | `reason` | Responses served from stale cache because Open-Meteo failed |
| `forecast_api_circuit_breaker_state` | | 0 closed, 1 half-open, 2 open |

Every target also has `environment`, `project` and `component` labels. `route` is one of `districts`, `weather`, `forecast`, `health_live`, `health_ready` and `other`; the district is never a label.

Ballerina's built-in metrics (`requests_total_value`, `response_time_seconds`, and so on) keep their names.

## SLIs and recording rules

Both SLOs count API requests only, not health checks. A 5xx is a failed request; a 4xx is the client's mistake and counts as good. Latency is the share of requests answered within 500 ms, read from the `le="0.5"` bucket.

| Series | Meaning |
|---|---|
| `environment:forecast_api_availability_errors:ratio_rate{5m,30m,1h,6h,30d}` | Share of requests that failed with a 5xx |
| `environment:forecast_api_latency_slow:ratio_rate{5m,30m,1h,6h,30d}` | Share of requests slower than 500 ms |
| `environment:forecast_api_{availability,latency}:burn_rate{5m,30m,1h,6h}` | Error ratio divided by the error budget (0.5% and 5%) |
| `environment:forecast_api_{availability,latency}:error_budget_remaining30d` | Share of the 30-day budget left: 1 untouched, 0 used up, below 0 over |
| `environment:forecast_api_requests:rate5m` and friends | Per-environment 5-minute rates that the 30-day rules add up |
| `forecast_api:slo_target:ratio{slo=...}` | The targets, 0.995 and 0.95, for dashboards |

The 30-day ratios add up recorded 5-minute rates instead of reading 30 days of raw counters at every evaluation, and run every 5 minutes. Prometheus keeps 35 days (see [`platform/openriti/observability/`](../openriti/observability/)).

## Alerts

Multi-window, multi-burn-rate alerts, from the Google SRE Workbook. An alert fires only while both windows are over the threshold: the long one shows the problem is real, the short one that it is still happening, so the alert clears soon after recovery.

| Alert | Severity | Burn rate over | Windows | Meaning |
|---|---|---|---|---|
| `ForecastApiAvailabilityBurnFast` | critical (page) | 14.4 | 1 h and 5 min | More than 7.2% of requests fail |
| `ForecastApiAvailabilityBurnSlow` | warning (ticket) | 6 | 6 h and 30 min | More than 3% fail |
| `ForecastApiLatencyBurnFast` | critical (page) | 14.4 | 1 h and 5 min | More than 72% take over 500 ms |
| `ForecastApiLatencyBurnSlow` | warning (ticket) | 6 | 6 h and 30 min | More than 30% take over 500 ms |
| `ForecastApiDown` | critical (page) | | 3 min | No pod answers Prometheus, or there is no pod |

- Staging and production only.
- Burn-rate alerts also need on average one request a minute in the long window, so one failure on an idle environment does not page.
- In Alertmanager, a page holds back the ticket for the same SLO and environment.

Alerts go to Discord through OpenRiti's own Alertmanager: `alertmanagerconfig-discord.yaml` adds a route for `project="kalaguna"` beside OpenRiti's. The operator only lets this AlertmanagerConfig match alerts labelled with its own namespace, so every alert carries `namespace="openchoreo-observability-plane"`. Record [0010](../../docs/decisions/0010-burn-rate-alerts-through-openriti-s-alertmanager.md) explains the choice, and [docs/runbook.md](../../docs/runbook.md) says what to do for each alert. `scripts/test-alert.sh` sends a test alert through the same route.

## Testing

```bash
scripts/test-rules.sh
```

It runs `promtool check rules` and `promtool test rules`, with a local promtool if there is one, otherwise in a short-lived pod that uses the cluster's Prometheus image. CI runs the same checks on every pull request.
