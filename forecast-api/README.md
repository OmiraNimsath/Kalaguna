# forecast-api

The Ballerina service that Kalaguna runs on OpenRiti. It serves current weather and daily forecasts for Sri Lanka's 25 districts, with [Open-Meteo](https://open-meteo.com) as the upstream.

The service is deliberately small. It exists to be run, measured and broken on purpose, so most of its code is about behaving well when the upstream does not: caching, serving stale data, timeouts, retries, a circuit breaker and metrics.

## Endpoints

| Method and path | Returns |
|---|---|
| `GET /districts` | The 25 districts with their coordinates |
| `GET /weather/{district}` | Current conditions: temperature, feels-like, humidity, rain, wind, weather code |
| `GET /forecast/{district}?days=3` | Daily forecast for 1 to 7 days (default 3): min/max temperature, rain chance and amount, weather code |
| `GET /health/live` | 200 while the process is running |
| `GET /health/ready` | 200 when the service can take traffic |

`{district}` is a lowercase slug, such as `colombo` or `nuwara-eliya`. Matching ignores case.

Example:

```bash
curl http://localhost:8080/weather/colombo
```

```json
{
  "district": { "slug": "colombo", "name": "Colombo", "latitude": 6.93548, "longitude": 79.84868 },
  "current": {
    "time": "2026-12-11T11:15",
    "temperatureC": 29.8,
    "feelsLikeC": 33.7,
    "humidityPercent": 67,
    "rainMm": 0.00,
    "windSpeedKmh": 19.3,
    "weatherCode": 3
  },
  "fetchedAt": "2026-12-11T05:57:59.087Z",
  "stale": false,
  "attribution": "Weather data by Open-Meteo.com (CC BY 4.0)"
}
```

`time` is local to Sri Lanka. `weatherCode` is a [WMO weather interpretation code](https://open-meteo.com/en/docs#weather_variable_documentation). `rainMm` covers all precipitation, including showers.

### Errors

| Status | When |
|---|---|
| 400 | `days` is not a whole number from 1 to 7 |
| 404 | Unknown district |
| 503 | Open-Meteo is unavailable and there is no cached data, fresh or stale |
| 500 | Unexpected error. This should not happen, and it will count against the availability SLO. |

Errors from the service itself have a JSON body: `{"error": "not_found", "message": "..."}`.

## How it behaves when Open-Meteo does not

- **One call per district.** A single upstream call returns both current conditions and the 7-day forecast, so `/weather` and `/forecast` share one cache entry.
- **Fresh for 15 minutes.** At most 25 districts × 4 refreshes an hour = 2,400 upstream calls a day, well under Open-Meteo's fair-use limit.
- **Stale on error.** If a refresh fails, cached data up to 6 hours old is served with `"stale": true` and the header `X-Data-Stale: true`. The `Age` header always says how old the data is, in seconds. Only when there is no usable data does the API return 503.
- **Timeouts and retries.** Each upstream call times out after 2 seconds. Timeouts and 5xx responses are retried up to 2 times, with a growing wait.
- **Circuit breaker.** When most recent upstream calls fail, the breaker opens and the service stops calling Open-Meteo for 30 seconds. Requests are then answered from the cache at once, instead of waiting on a dead dependency.
- **Readiness ignores the upstream.** `/health/ready` does not check Open-Meteo. If it did, an upstream outage would make Kubernetes take every pod out of service and turn a partial problem into a full outage.

## Configuration

Every value below can be set in `Config.toml` under `[omiranimsath.forecast_api]`, or per environment. Defaults are in [config.bal](config.bal).

| Setting | Default | Meaning |
|---|---|---|
| `port` | `8080` | Port the API listens on |
| `upstreamBaseUrl` | `https://api.open-meteo.com` | Open-Meteo base URL. In staging it will point at Toxiproxy. |
| `upstreamTimeoutSeconds` | `2` | Timeout for one upstream call |
| `upstreamRetryCount` | `2` | Retries after a timeout or 5xx |
| `upstreamRetryIntervalSeconds` | `0.2` | Wait before the first retry |
| `upstreamRetryBackOffFactor` | `2.0` | Multiplier for each later retry wait |
| `upstreamRetryMaxWaitSeconds` | `1` | Longest wait between retries |
| `breakerWindowSeconds` | `30` | Window the circuit breaker looks at |
| `breakerBucketSeconds` | `3` | Bucket size inside that window |
| `breakerMinRequests` | `3` | Upstream calls needed before the breaker may open |
| `breakerFailureThreshold` | `0.5` | Share of failed calls that opens the breaker |
| `breakerResetSeconds` | `30` | How long the breaker stays open |
| `freshSeconds` | `900` | Age up to which cached data is fresh |
| `staleLimitSeconds` | `21600` | Age up to which cached data may be served when stale |

[Config.toml](Config.toml) holds local defaults only and never secrets. It turns on metrics.

## Metrics

Metrics are served in Prometheus format on port **9797** at `/metrics`, separate from the API port.

| Metric | Labels | What it shows |
|---|---|---|
| `forecast_api_requests_total` | `route`, `status_class` | Requests answered, by route and 2xx/3xx/4xx/5xx, for the availability SLI |
| `forecast_api_request_duration_seconds` | `route`, `le` | Latency histogram per route. Its 0.5 s bucket is there for the latency SLI. |
| `forecast_api_cache_requests_total` | `result` (`hit`, `miss`) | Cache behaviour |
| `forecast_api_upstream_calls_total` | `outcome` | Upstream calls: `success`, `timeout`, `server_error`, `circuit_open`, ... |
| `forecast_api_stale_responses_total` | `reason` | Responses served from stale cache |
| `forecast_api_circuit_breaker_state` | | 0 closed, 1 half-open, 2 open |

`route` is one of `districts`, `weather`, `forecast`, `health_live`, `health_ready` and `other`. The district is never a label, so the number of series stays fixed. Ballerina's built-in metrics (`requests_total`, `response_time_seconds`, ...) are exported too; they label each request with its raw URL and also count the service's own calls to Open-Meteo, so the SLIs use the counters above.

Ballerina's exporter has two quirks worth knowing:

- It adds `_value` to counter and gauge names, so `forecast_api_requests_total` is exported as `forecast_api_requests_total_value`.
- It replaces characters such as `/`, `{` and `+` in label values with `_`. Route labels therefore use plain words (`weather`, `forecast`, ...), and the histogram's `le="+Inf"` bucket comes out as `le="_Inf"`.

Prometheus corrects both when it scrapes the service, so dashboards and rules use the standard names: see [platform/prometheus](../platform/prometheus/README.md).

## Running it locally

You need [Ballerina](https://ballerina.io/downloads/) 2201.13.7. Newer 2201.14 releases need Java 25, which OpenRiti v1.3.4's Ballerina buildpack does not install, so the project stays on the 2201.13 line.

```bash
bal run                 # API on :8080, metrics on :9797
bal test                # unit and service tests
```

To use another port, for example when 8080 is taken: `bal run -- -Cport=8090`.

## On OpenRiti

OpenRiti builds this folder with its Ballerina buildpack. [workload.yaml](workload.yaml) tells it which ports to expose:

- `api` (8080) is routed through the environment's gateway.
- `metrics` (9797) is a port on the component's Service with project visibility, so Prometheus can scrape it, but it has no gateway route.

The buildpack deletes the source folder from the image, so `Config.toml` is not in it. `workload.yaml` has OpenRiti mount the file at `/etc/forecast-api/Config.toml` and points `BAL_CONFIG_FILES` at it. Each environment can replace that file through its ReleaseBinding.

`workload.yaml` also sizes the JVM through `JAVA_TOOL_OPTIONS`: a 160 MiB heap, caps on metaspace, code cache and direct memory, 2 CPUs, and exit on heap exhaustion. Normally the JVM sizes itself from its container's limits, but the JDK 21.0.5 the buildpack installs looks at `/proc/cgroups` first, where WSL2's kernel lists the memory controller as disabled. It then ignores the limits and sizes itself for the whole machine: a 2.4 GiB heap ceiling and 85 threads inside a 512 MiB container, which was OOMKilled after 12 minutes. With the caps, a pod starts at about 225 MiB and stayed near 300 MiB under 160 requests a second.

## Tests

`bal test` runs:

- **unit tests** for district lookup and data sanity, input checks, cache freshness, route labels and error handling
- **service tests** that make real HTTP calls to the API, which talks to a mock Open-Meteo. They cover caching, stale data, the 6-hour limit, timeouts, retries on 5xx, and readiness during an upstream outage.

The tests use [tests/Config.toml](tests/Config.toml), which shortens the cache times to seconds so the stale-data tests run quickly.

## Data

[district_data.bal](district_data.bal) holds each district's main town, from [GeoNames](https://www.geonames.org). Each entry keeps its GeoNames ID, so it can be checked at `https://www.geonames.org/<id>`.

The data is compiled into the service rather than read from a file, because OpenRiti's Ballerina buildpack deletes the source folder from the image. The tests check that there are 25 districts, that every town falls inside Sri Lanka, and that no slug or name appears twice.

Weather data by [Open-Meteo.com](https://open-meteo.com), licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
