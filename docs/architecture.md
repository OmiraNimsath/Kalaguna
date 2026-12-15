# Architecture

How Kalaguna's pieces fit together: what runs where, and the four flows through it.
- **Deploy:** from a commit to a running pod.
- **Request:** from a client to Open-Meteo and back.
- **Metrics:** from a request to a number in Prometheus.
- **Alerts:** from a burn rate to a Discord message.

Everything runs on one k3d cluster: on a laptop in WSL2, or on one EC2 machine for the AWS proof. [PROJECT_PLAN.md](../PROJECT_PLAN.md) has the reasoning behind the design, and [decisions/](decisions/) records each significant choice.

```mermaid
flowchart LR
  gh[GitHub: this repo] -->|WorkflowRun| build

  subgraph cluster[k3d cluster]
    subgraph wp[OpenRiti workflow plane]
      build[Argo Workflows + Ballerina buildpack] <-->|mirror and layer cache| zot[(Zot)]
      build -->|image| reg[(registry :10082)]
    end

    subgraph cp[OpenRiti control plane]
      ctl[controllers: Component, ReleaseBinding] --- portal[Backstage portal :8080]
    end

    subgraph dp[OpenRiti data plane]
      gw[gateway :19080]
      dev[forecast-api development x1]
      stg[forecast-api staging x2]
      prd[forecast-api production x2]
      toxi[Toxiproxy] --> stub[Open-Meteo stub]
      gw --> dev & stg & prd
      stg --> toxi
    end

    subgraph op[OpenRiti observability plane]
      prom[(Prometheus)] --> am[Alertmanager]
      ogw[gateway :11080]
    end

    graf[Grafana] -->|PromQL| prom
    ogw --> graf
  end

  client[client] --> gw
  dev & prd -->|HTTPS| om[Open-Meteo]
  prom -->|scrape :9797| dev & stg & prd
  am -->|webhook| discord[Discord]
  reg --> dev
```

## What runs where

| Namespace | What runs there | Whose |
|---|---|---|
| `openchoreo-control-plane` | OpenRiti's controllers, its API, and the Backstage portal | OpenRiti |
| `openchoreo-workflow-plane` | Argo Workflows, the image registry, and the Zot build cache | OpenRiti, plus Kalaguna's cache fixes |
| `openchoreo-data-plane` | The gateway every API request comes through | OpenRiti |
| `dp-default-kalaguna-<environment>-<hash>` | `forecast-api` in that environment; in development and staging, also the stub and Toxiproxy | Kalaguna's components |
| `openchoreo-observability-plane` | Prometheus, Alertmanager, OpenSearch (logs and traces), and the observability gateway. Kalaguna adds a ServiceMonitor, two PrometheusRules, an AlertmanagerConfig and the Discord Secret here | OpenRiti, plus Kalaguna's monitoring |
| `grafana` | Grafana and its dashboards | Kalaguna |

Kalaguna changes OpenRiti's install in a few places, listed in [platform/openriti/README.md](../platform/openriti/README.md). Each change fixes something that broke on a laptop: CPU and memory limits, Prometheus retention, the build cache, and one NetworkPolicy so Grafana can reach Prometheus.

### Addresses

| What | Address |
|---|---|
| API | `http://<environment>-default.openchoreoapis.localhost:19080/forecast-api-api/...` |
| OpenRiti portal | http://openchoreo.localhost:8080 |
| Grafana | http://grafana.openchoreo.localhost:11080 |
| Argo Workflows (builds) | http://localhost:10081 |

`*.localhost` names resolve to the local machine, so these only work on the machine running the cluster.

## Deploy flow

1. A `WorkflowRun` builds `forecast-api` from the `develop` branch, using the workflow settings on the component in [component.yaml](../platform/openriti/component.yaml). `scripts/setup.sh` starts the first one, and `scripts/build.sh` any later one.
2. The build runs in Argo Workflows with OpenRiti's Ballerina buildpack. Base images and the JDK and Ballerina layers come from the Zot cache, so a build downloads about 44 MB instead of 670 MB. The image is tagged with the commit and pushed to the cluster's registry.
3. OpenRiti records a **ComponentRelease**: the image plus a snapshot of the workload's configuration.
4. The component has `autoDeploy: true`, so the release is deployed to **development** straight away.
5. `scripts/promote.sh staging`, then `scripts/promote.sh production`, point the next environment's ReleaseBinding at the same release, with that environment's own settings from [platform/openriti/environments/](../platform/openriti/environments/). Nothing is rebuilt. The script waits for the rollout to finish.

On the laptop, steps 1 and 5 are started by hand, because GitHub cannot reach the cluster. On the AWS proof, GitHub Actions starts them, signed in with OIDC (decision 0015). A push to `develop` that changes `forecast-api/` runs `scripts/build.sh` on the instance through Systems Manager, and promotions run from the same workflow, production only after approval. Another workflow creates and destroys the AWS environment itself.

| Environment | Pods | CPU request / limit | Memory request / limit | Upstream | Fresh / stale limit |
|---|---|---|---|---|---|
| development | 1 | 100m / 500m | 256 / 512 MiB | Open-Meteo | 15 min / 6 h |
| staging | 2 | 200m / 1 | 320 / 512 MiB | Toxiproxy → stub | 60 s / 300 s |
| production | 2 | 200m / 1 | 320 / 512 MiB | Open-Meteo | 15 min / 6 h |

Startup, readiness and liveness probes come from OpenRiti's `health-probes` trait. Readiness never depends on Open-Meteo, so an upstream outage cannot take pods out of service.

## Request flow

1. A client calls the gateway on port 19080. The host name picks the environment, and the path prefix `/forecast-api-api` picks the component.
2. `forecast-api` looks the district up in its **in-memory cache**. Each pod has its own cache.
   - **Fresh** (younger than 15 minutes; 60 s in staging): answered from the cache.
   - **Not fresh, and the upstream is working:** it calls Open-Meteo, stores the answer and returns it.
   - **Not fresh, and the last upstream call failed:** it returns the cached copy at once, marked `"stale": true` and `X-Data-Stale: true`, and refreshes the district in the background, one refresh per district at a time ([decision 0012](decisions/0012-serve-stale-data-while-the-upstream-is-failing.md)).
   - **No cached data, or older than the stale limit** (6 hours; 300 s in staging), and the upstream fails: `503`.
3. Calls to Open-Meteo:
   - **Timeout:** 2 s.
   - **Retries:** up to 2 more attempts, 0.2 s and 0.4 s apart, for a 5xx or a connection that could not be made. A timeout is never retried.
   - **Circuit breaker:** opens when more than half of the calls in the last 30 s failed, and tries again after 30 s.

Unknown districts get `404`, and a bad `days` value gets `400`. Neither touches the upstream.

## Metrics flow

1. `forecast-api` serves Prometheus metrics on port 9797, through Ballerina's Prometheus extension. On top of Ballerina's built-in metrics, it counts:
   - requests by route and status class, and a latency histogram whose buckets include the SLO's 500 ms
   - cache hits and misses, upstream calls by outcome, retries, stale answers, and the breaker state
2. OpenRiti's NetworkPolicy keeps port 9797 closed to other namespaces. Kalaguna's `prometheus-scrape` trait adds a second policy that admits only Prometheus, and only on that port ([decision 0007](decisions/0007-a-trait-opens-the-metrics-port.md)).
3. A ServiceMonitor scrapes every environment every 30 s and labels each target with its `environment`. It also undoes two quirks of Ballerina's exporter: the `_value` suffix on counters, and `le="_Inf"`.
4. Recording rules turn the counters into SLIs per environment ([decision 0008](decisions/0008-slis-from-the-service-s-own-metrics.md)):
   - error ratios over 5 minutes, 30 minutes, 1 hour, 6 hours and 30 days
   - burn rates
   - the 30-day error budget left

   Prometheus keeps 35 days, so the 30-day SLOs always have their data.
5. Grafana reads Prometheus. The four dashboards (service overview, SLOs, upstream, resources) are JSON in [platform/grafana/dashboards/](../platform/grafana/dashboards/), loaded read-only.

The SLIs count only requests that reach `forecast-api`. A request that fails at the gateway, for example while no pod is ready, never reaches the service. `ForecastApiDown` covers that gap from the scrape side, and k6 sees it from the client side.

## Alert flow

1. Alert rules compare burn rates over two windows each, in staging and production. A page needs a burn rate over 14.4 for both 1 hour and 5 minutes; a ticket needs over 6 for both 6 hours and 30 minutes. `ForecastApiDown` fires when no pod can be scraped for 3 minutes ([decision 0010](decisions/0010-burn-rate-alerts-through-openriti-s-alertmanager.md)).
2. OpenRiti's Alertmanager routes every alert labelled `project="kalaguna"` to Discord, through Kalaguna's AlertmanagerConfig:
   - the first message comes after 30 s, and updates at most every 5 minutes
   - a page holds back the ticket for the same SLO and environment
3. The Discord webhook URL lives only in the Secret `kalaguna-discord-webhook`. Each message links to its section of the [runbook](runbook.md) and to the SLO dashboard.

## Drill setup in staging

Staging never calls Open-Meteo. Its `Config.toml` points `forecast-api` at Toxiproxy, which forwards to an nginx stub that serves recorded Open-Meteo responses for the 25 districts ([decision 0011](decisions/0011-drill-tools-as-openriti-components.md)). Both are ordinary OpenRiti components, promoted like `forecast-api`.

`scripts/drill.sh` adds latency or cuts the connection through Toxiproxy's admin API, and records what clients and Prometheus saw. The results are in [drills/](drills/README.md).

## Known limits

- **The cache is per pod and in memory.** A pod that restarts during an upstream problem has no stale data to fall back on, and returns 503 until the upstream recovers. The [slow upstream drill rerun](drills/results/2026-12-13T2104Z-slow-upstream.md) saw exactly this when a laptop stall restarted a pod. A shared cache, such as Redis, would survive restarts, at the cost of another component to run.
- **One node.** k3d runs everything on one machine, so two replicas protect against a pod failing, not the machine. On a laptop, Windows paging out WSL's memory stalls the whole cluster ([runbook](runbook.md#cluster-under-stress)).
- **`.localhost` addresses.** They work only on the machine running the cluster. On the AWS proof, nginx on port 80 adds production's host name, so the API answers on the instance's public address ([decision 0014](decisions/0014-public-api-through-nginx-on-port-80.md)).
- **Staging only has traffic during tests,** so its 30-minute and 6-hour alert windows hold little more than the tests themselves. That makes the ticket alert fire earlier than it would with steady traffic.
