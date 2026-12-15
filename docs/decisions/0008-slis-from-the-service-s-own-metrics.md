# 0008. SLIs from the service's own metrics, as recording rules

- Date: 2026-12-12
- Status: accepted

## Context

The two SLOs are 99.5% of requests without a 5xx, and 95% of requests answered within 500 ms, both over 30 rolling days.

Ballerina exports request metrics on its own, but they do not fit an SLI well:

- `requests_total` has the status code, but labels each request with its raw URL, so there is one series per district. It also counts the interceptor and the calls the service makes to Open-Meteo under the same name.
- Response times come as per-URL summaries (mean, max, quantiles). Quantiles cannot be added up across pods, and "the share of requests under 500 ms" cannot be read from them.

Prometheus on OpenRiti scrapes every 30 s and kept 10 days of data.

## Decision

- The service records its own `forecast_api_requests_total{route, status_class}` and a latency histogram `forecast_api_request_duration_seconds` with a bucket at exactly 0.5 s. Both use six fixed routes and never the district, and every series is registered at start-up.
- Health checks are left out of both SLIs: probes would add thousands of easy successes and hide real failures. A 4xx counts as good, because it is the client's mistake.
- Recording rules in [platform/prometheus/rules/](../../platform/prometheus/rules/) compute, per environment, the error and slow ratios over 5m, 30m, 1h and 6h, their burn rates, and the 30-day ratios and error budget left. Dashboards and alerts read these, so every view uses one definition.
- The 30-day ratios add up recorded 5-minute rates, every 5 minutes, instead of reading 30 days of raw counters at every evaluation.
- Prometheus keeps 35 days, with a 9 GiB size cap that holds about 40 days at the current rate.
- promtool unit tests check the rules against values worked out by hand, in CI.

## Consequences

- Few, fixed series: 24 for the counter and 48 buckets per pod, whatever the traffic.
- The latency SLI reads straight from a bucket boundary, with no estimating between buckets.
- The SLIs measure what the service answers. Requests that never reach it (a gateway timeout, or no pod running) are not counted. That gap is accepted for now; the pod-loss drill shows how big it is.
- The service carries a little metrics code that Ballerina could, in principle, have provided.
- Two exporter quirks have to be corrected at scrape time, in the ServiceMonitor: the `_value` name suffix and `le="_Inf"`.
