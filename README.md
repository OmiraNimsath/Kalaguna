# Kalaguna

A weather API for Sri Lanka's 25 districts, written in Ballerina and run on [OpenRiti](https://openriti.dev) on Kubernetes. OpenRiti builds it and promotes it from development to staging to production. Prometheus and Grafana add what OpenRiti's portal does not show: request rates, errors and response times, two SLOs, and burn-rate alerts to Discord. k6 load tests and failure drills check that all of it works when it matters.

> **Status:** `v1.0.0`. Built and measured on a laptop (k3d in WSL2), then deployed to a single AWS EC2 instance by GitHub Actions, tested there and destroyed. Nothing is running on AWS now. The blog post [My first Ballerina API: a weather service for Sri Lanka's 25 districts](https://medium.com/@OmiraNimsath/my-first-ballerina-api-a-weather-service-for-sri-lankas-25-districts-8ab421dd2775) covers Ballerina and what the slow upstream drill found.

## Why

OpenRiti (formerly OpenChoreo) is an open-source internal developer platform. It builds services from Git, deploys them to Kubernetes and promotes them between environments. Its portal shows each component's CPU, memory, network, logs and traces. It does not show whether the service is meeting its users' expectations: how many requests fail, how slow they are, and how fast the error budget is going.

Kalaguna runs one real service on OpenRiti the way a platform team would, and adds that missing layer. The weather API is deliberately small. It is the service being run, not the point of the project.

## What it does

| Piece | What it is |
|---|---|
| `forecast-api` | Ballerina service: current weather and 1 to 7 day forecasts for 25 districts, from [Open-Meteo](https://open-meteo.com). In-memory cache, stale data when the upstream fails, timeouts, retries and a circuit breaker |
| OpenRiti v1.3.4 | Builds the service with its Ballerina buildpack, deploys every build to development, and promotes releases to staging and production |
| Prometheus (OpenRiti's own) | Scrapes the service's request, latency, cache and upstream metrics. Recording rules turn them into SLIs, burn rates and the 30-day error budget |
| Alertmanager (OpenRiti's own) | Sends multi-window burn-rate alerts to Discord, each linked to its runbook section |
| Grafana | Four dashboards kept as code: service overview, SLOs, upstream, resources |
| k6, Toxiproxy and a stub | Load tests and failure drills in staging, which never calls the real Open-Meteo |
| GitHub Actions | `bal test`, promtool rule tests, kubeconform with OpenRiti's schemas, dashboard checks, `k6 inspect`, ShellCheck, actionlint and `terraform validate` on every pull request. A second pipeline deploys and destroys the AWS environment, signing in with OIDC instead of stored keys, after manual approval. Its delivery workflow, which builds and promotes new versions there, has not been run yet |

[docs/architecture.md](docs/architecture.md) shows how the pieces connect, and follows a request, a deploy, a metric and an alert through them.

## SLOs and alerts

| SLO | Target | Window |
|---|---|---|
| Availability | 99.5% of requests do not fail with a 5xx | 30 days, rolling |
| Latency | 95% of requests answered within 500 ms | 30 days, rolling |

4xx responses count as good: they are the client's mistake. Alerts use the multi-window, multi-burn-rate method from the [Google SRE Workbook](https://sre.google/workbook/alerting-on-slos/):

- **Page:** burn rate over 14.4 for both the last hour and the last 5 minutes.
- **Ticket:** burn rate over 6 for both 6 hours and 30 minutes.
- **`ForecastApiDown`:** covers the case the SLIs cannot see, when no pod can be scraped.

Every alert links to its section of the [runbook](docs/runbook.md).

## Results

### Load (staging, two pods with 1 CPU and 512 MiB each)

| Test | Requests | Failed | p95 | Notes |
|---|---|---|---|---|
| Steady, 20/s for 15 min | 18,001 | 0 | 10 ms | |
| Spike to 200/s | 35,399 | 1 (0.003%) | 6 ms | CPU peaked at 0.2 of each pod's 1 CPU |

The first steady run failed: the laptop ran out of memory and stalled the whole cluster. The [load results](load/README.md) explain what happened and the fix.

### Failure drills (staging)

Each drill's expected result was committed before it ran ([docs/drills/](docs/drills/README.md)).

| Drill | What happened |
|---|---|
| Slow upstream (3 s for 3 min) | Stale cache answered every request; no alert. But 9.5% of requests waited about 7.4 s each, which led to the fix below |
| Upstream outage (8 min) | No errors for 3 minutes while the cache lasted, then about 85% 503s. Ticket alert after about 5 m 50 s, page after about 7 m 30 s |
| Recovery | Last 503 23 s after the upstream came back. Page resolved after 5 minutes, ticket after 30 |
| Pod loss | No failed request; the replacement pod was ready in 11 s |
| Slow upstream, after the fix | Measured only in a 2-minute window between laptop stalls. 1.3% of requests were slower than 500 ms (11% before the fix), and the slowest took 2.1 s (7.4 s before). It was not repeated on AWS |

### On AWS (one `t3a.xlarge`, 2026-12-15)

| Test | What happened |
|---|---|
| Deploy from GitHub Actions | The first run found four bugs, since fixed. The next fresh deploy passed, taking 24 minutes |
| Steady load, 20/s for 15 min | **Failed its threshold:** 134 of 17,933 requests (0.75%), after a staging pod stalled in the first minute and was restarted. The cause is not known ([details](load/README.md#on-aws)) |
| Upstream outage (8 min) | No errors for about 3 m 30 s, then 503s. Ticket alert after about 8 minutes. No page, because the load test just before kept the 1-hour burn rate under the threshold ([details](docs/drills/README.md#results-on-aws-2026-12-15)) |

**The fix.** The slow upstream drill showed two problems. A lookup with stale data still waited for the upstream before using it. And Ballerina's circuit breaker let a burst of trial calls through after each reset. Now:
- while the upstream is failing, stale data is returned at once and refreshed in the background
- timeouts are no longer retried

[Decision 0012](docs/decisions/0012-serve-stale-data-while-the-upstream-is-failing.md) has the details.

### What the outage looked like

Grafana during the upstream outage drill (2026-12-13, 19:21 to 19:30 UTC, staging):

![SLO dashboard: the availability burn rate passing the page and ticket thresholds, and the error budget falling](docs/assets/screenshots/outage-slos.png)

*SLOs.* The 5-minute burn rate peaks at 148×, and the 1-hour rate crosses the page line at 14.4. Staging's 30-day budget is far below zero because staging's traffic is almost all drills.

![Upstream dashboard: open circuit breakers on both pods, then stale responses, then cache misses once the cache ran out](docs/assets/screenshots/outage-upstream.png)

*Upstream.*
- Both breakers open (red) for the outage.
- Calls fail fast as `circuit_open`.
- Stale answers cover the first minutes, until the cache runs out.

The retries panel is empty because the retry counter was added after this drill.

![Service overview: 5xx share rising to about 74% after the stale data ran out, then falling to zero after recovery](docs/assets/screenshots/outage-overview.png)

*Service overview.* No errors while stale data lasted, then a 5xx share of up to 74% (per minute), and back to zero within a minute of recovery.

![Resources dashboard during the spike test: each pod's CPU peaking at 0.19 of its 1 CPU, memory steady near 258 MiB](docs/assets/screenshots/spike-resources.png)

*Resources during the 200 requests a second spike test.* Each pod used at most 0.19 of its 1 CPU, with memory steady near 258 MiB.

### What else the project found

- **The laptop itself was the biggest risk.** Every restart storm came from Windows paging out WSL's memory. The WSL limit went *down* from 10 to 9 GB, and k3s's own metrics, which nothing read, were dropped from Prometheus. The [runbook](docs/runbook.md#cluster-under-stress) has the signs.
- **OpenRiti on a laptop needed a few fixes**, each kept in the repo with its reason ([platform/openriti/](platform/openriti/README.md)):
  - CPU and memory limits that killed the identity provider, the Prometheus operator and the OpenTelemetry collector
  - two problems in the build cache for Ballerina builds, and two in its registry mirror
  - a NetworkPolicy that kept Prometheus out of the service's metrics port, opened by a trait
- **Ballerina's exporter** writes counters with a `_value` suffix and the top histogram bucket as `le="_Inf"`. The ServiceMonitor repairs both.

## Running it

You need a Linux or WSL2 machine with Docker Engine, k3d, kubectl, Helm, jq and curl, about 9 GB of memory for the cluster, and 4 CPUs. On WSL2, first follow section 6 of [PROJECT_PLAN.md](PROJECT_PLAN.md).

```bash
scripts/setup.sh --install-openriti
```

It installs OpenRiti v1.3.4 with OpenRiti's own installer, pinned and checksum-verified, then sets up everything Kalaguna adds:
- its changes to OpenRiti's install
- the project and component, and the first build
- the monitoring and alerts. It asks for a Discord webhook URL without echoing it; press Enter to skip
- Grafana
- the drill tools
- the first promotions

It ends by checking every environment and printing the URLs. Expect 30 to 45 minutes and about 4 GB of downloads. It is safe to run again, and a re-run never promotes a release.

Then:

```bash
curl http://production-default.openchoreoapis.localhost:19080/forecast-api-api/weather/colombo
scripts/load-test.sh steady          # 15 minutes of load on staging
scripts/drill.sh outage              # cut staging's upstream and watch the alerts
scripts/teardown.sh                  # delete everything
```

[scripts/README.md](scripts/README.md) lists every script.

## Repository layout

```
forecast-api/        Ballerina service, tests and Config.toml
platform/
  openriti/          Project, component, environments, trait, and every change to OpenRiti's install
  prometheus/        ServiceMonitor, SLO recording rules, alerts, Discord route, promtool tests
  grafana/           Helm values, dashboards as JSON, NetworkPolicy
  drills/            Open-Meteo stub and Toxiproxy for staging
load/                k6 scripts and saved results
scripts/             setup, teardown, promote, load tests, drills
infra/aws/           Terraform for one evening on AWS EC2
infra/aws-bootstrap/ One-time AWS setup for the pipeline: state bucket, OIDC trust, roles
docs/                Architecture, runbook, decision records, drill write-ups, day-1 test run
PROJECT_PLAN.md      The plan, with notes where results changed it
```

## Documents

| Document | What it covers |
|---|---|
| [docs/architecture.md](docs/architecture.md) | Components, namespaces, and the deploy, request, metrics and alert flows |
| [docs/runbook.md](docs/runbook.md) | What to do for each alert, rollbacks, silences, and keeping the cluster healthy |
| [docs/decisions/](docs/decisions/README.md) | Fifteen decision records, from choosing OpenRiti to deploying AWS from GitHub Actions |
| [docs/drills/](docs/drills/README.md) | Each failure drill: expectation, timeline, findings |
| [docs/day-1-test-run.md](docs/day-1-test-run.md) | The first OpenRiti install on WSL2, and what its docs leave out |
| [load/README.md](load/README.md) | Load tests and their results |
| [infra/aws/README.md](infra/aws/README.md) | The AWS proof: what Terraform creates, how GitHub Actions deploys it, and how to use it |
| [PROJECT_PLAN.md](PROJECT_PLAN.md) | Goals, design, SLOs, milestones, risks |

## Git workflow

GitFlow:

- `main` holds released versions only, and every merge is tagged.
- `develop` is the default and integration branch.
- Work happens on `feature/<name>` branches and reaches `develop` by pull request, after CI passes.

Commits use conventional prefixes (`feat:`, `fix:`, `docs:`, `ci:`, `test:`, `chore:`), with a body explaining what changed and why.

## Data and credits

Weather data by [Open-Meteo.com](https://open-meteo.com), licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Every API response carries the same credit.

## License

[Apache License 2.0](LICENSE), the same license Ballerina and OpenRiti use.
