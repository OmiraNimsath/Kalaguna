# prometheus

How `forecast-api`'s metrics get into OpenRiti's Prometheus, and the rules that turn them into SLIs.

| File | What it does |
|---|---|
| `servicemonitor-forecast-api.yaml` | Scrapes `forecast-api` on its `metrics` port in every environment, labels each target with its `environment`, and fixes two quirks of Ballerina's exporter |
| `rules/forecast-api-slos.yaml` | Recording rules for the two SLOs: error ratios, burn rates and the 30-day error budget, per environment |
| `tests/forecast-api-slos.test.yaml` | promtool unit tests for those rules |

Prometheus also has to be allowed to reach port 9797. That is done by the `prometheus-scrape` trait in [`platform/openriti/traits/`](../openriti/traits/).

## Apply

```bash
kubectl apply -f servicemonitor-forecast-api.yaml
kubectl apply -f rules/forecast-api-slos.yaml
```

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

## Testing

```bash
scripts/test-rules.sh
```

It runs `promtool check rules` and `promtool test rules`, with a local promtool if there is one, otherwise in a short-lived pod that uses the cluster's Prometheus image. CI runs the same checks on every pull request.
