# Kalaguna: project plan

Kalaguna is a weather API for Sri Lanka's 25 districts. It runs on OpenRiti on Kubernetes, with SLOs, dashboards and alerts in Prometheus and Grafana.

**Status:** `v1.0.0`, 15 December 2026. Local development finished on 14 December, and the AWS proof ran on 15 December, deployed by GitHub Actions and destroyed afterwards. What happened, including what failed on AWS, is in [README.md](README.md), [docs/](docs/README.md) and [load/](load/README.md). The blog post, [My first Ballerina API: a weather service for Sri Lanka's 25 districts](https://medium.com/@OmiraNimsath/my-first-ballerina-api-a-weather-service-for-sri-lankas-25-districts-8ab421dd2775), is published on Medium. It covers Ballerina and the slow upstream drill, not the SLO post outlined in section 13.

This file is the plan as written, with changes marked where results overturned it. Notably, decision 0012 changed the retries, and the WSL memory limit went down, not up.

**Author:** Omira Kularatne
**Last updated:** 14 December 2026

---

## 1. Summary

OpenRiti, the open-source internal developer platform that used to be called OpenChoreo, builds services from Git, deploys them to Kubernetes, and promotes them from development to staging to production. Its portal shows each component's CPU, memory and network use, logs and traces. It does not show request rate, errors, response times or SLOs.

Kalaguna runs one real service on OpenRiti the way a platform team would, and adds that missing request-level view:

- a small **Ballerina** API that serves weather for Sri Lanka's 25 districts from Open-Meteo
- built and promoted by **OpenRiti**
- request metrics from Ballerina's built-in observability, collected by OpenRiti's own **Prometheus**
- **Grafana** dashboards, two SLOs and burn-rate alerts to Discord
- tested with load (k6) and failure drills (Toxiproxy)
- deployed once, briefly, to AWS for proof

The weather API is deliberately small. It is the service being run, not the reason for the platform.

## 2. Goals and non-goals

### Goals

1. Run a service on OpenRiti end to end: build from this repo, deploy, and promote it through development, staging and production.
2. Add request-level monitoring: request rate, errors and response times, with SLOs and burn-rate alerts.
3. Show it working under load and under failure, with evidence: dashboards, alerts and recovery.
4. Make it reproducible: one script to set it up locally, and Terraform for a short AWS deployment.
5. Write it up: a README, a runbook, decision records, a blog post and a 3–5 minute demo video.

### Non-goals

- A web front end. The OpenRiti portal, Grafana and Discord show everything the demo needs.
- User accounts, payments, or a database beyond an in-memory cache.
- High availability across clusters or regions.
- Running on AWS long term. The AWS deployment exists only to capture proof.

## 3. Stack: why each piece is there

| Piece | Role in Kalaguna | Why it's here |
|---|---|---|
| **OpenRiti** v1.3.4 | Builds, deploys and promotes the service | The platform the project is about (Choreo Labs, open source, CNCF Sandbox) |
| **Kubernetes** (k3d) | Runs OpenRiti and the service | OpenRiti runs only on Kubernetes; k3d runs it inside Docker on one machine |
| **Ballerina** | Language of `forecast-api` | Choreo Labs' language for APIs; OpenRiti builds it directly; built-in Prometheus metrics, retries and circuit breaker |
| **Prometheus** | Collects and stores metrics | Already part of OpenRiti's observability plane |
| **Grafana** | Dashboards, SLOs, alerts | Fills the gap: OpenRiti doesn't show request-level metrics or SLOs |
| **Open-Meteo** | Weather data | Free, no API key, good coverage of Sri Lanka |
| **Toxiproxy** | Injects latency and outages | Makes failure drills repeatable |
| **k6** | Load tests | Puts traffic on the graphs and tests the SLOs |
| **GitHub Actions** | Tests and checks on every pull request | Catches broken code, rules and manifests before OpenRiti builds them |
| **Terraform + AWS EC2** | Short proof deployment | Repeatable setup and clean teardown, under $5 |
| **Discord** | Alert destination | Simple webhook, easy to show on video |

## 4. Architecture

```
                 GitHub (this repo)
                        │ push
                        ▼
      OpenRiti build plane (Argo Workflows, Ballerina buildpack)
                        │ image
                        ▼
      OpenRiti data plane, on k3d
      development ──promote──▶ staging ──promote──▶ production

        client ──▶ forecast-api (Ballerina) ──▶ Open-Meteo        (production)
                         │                └──▶ Toxiproxy ──▶ stub (staging drills)
                         │ /metrics (port 9797)
                         ▼
      OpenRiti observability plane
        Prometheus (metrics) · OpenSearch (logs, traces)
                         │
                         ▼
      Grafana: dashboards · SLOs · burn-rate alerts ──▶ Discord
```

Three flows:

- **Deploy:** a push to this repo, then an OpenRiti build (Ballerina buildpack), then an image deployed to development, then promoted to staging and production.
- **Request:** a client calls `forecast-api`. The API answers from its cache, or calls Open-Meteo (through Toxiproxy and a stub in staging drills).
- **Metrics:** Ballerina exposes metrics on `:9797/metrics`. OpenRiti's Prometheus scrapes them, recording rules turn them into SLIs, and Grafana shows them and sends alerts.

## 5. The service: `forecast-api`

### Endpoints

| Method and path | Returns |
|---|---|
| `GET /districts` | The 25 districts with their coordinates |
| `GET /weather/{district}` | Current conditions: temperature, feels-like, humidity, rain, wind, weather code |
| `GET /forecast/{district}?days=3` | Daily forecast for 1–7 days (default 3): min/max temperature, rain chance and amount, weather code |
| `GET /health/live` | 200 while the process is running |
| `GET /health/ready` | 200 when the service is ready to take traffic |

`{district}` is a lowercase slug, such as `colombo` or `nuwara-eliya`. Unknown districts return 404.

`/health/ready` does **not** depend on Open-Meteo. If it did, an Open-Meteo outage would make Kubernetes take every pod out of service and turn a partial problem into a full outage.

### Districts

Ampara, Anuradhapura, Badulla, Batticaloa, Colombo, Galle, Gampaha, Hambantota, Jaffna, Kalutara, Kandy, Kegalle, Kilinochchi, Kurunegala, Mannar, Matale, Matara, Monaragala, Mullaitivu, Nuwara Eliya, Polonnaruwa, Puttalam, Ratnapura, Trincomalee, Vavuniya.

Each district uses the coordinates of its main town, stored in one data file in the repo with its source noted.

### Upstream: Open-Meteo

- Forecast API: `https://api.open-meteo.com/v1/forecast`. One call returns both current conditions and the daily forecast for one location.
- Free for non-commercial use, with no API key, under 10,000 calls a day. The data needs attribution, so the README and API responses credit Open-Meteo.
- Load tests and drills never hit Open-Meteo directly (see section 8).

### Caching

- In-memory cache per district (Ballerina `cache` module). Data is **fresh for 15 minutes**.
- At most 25 districts × 4 refreshes an hour = 2,400 upstream calls a day, well under the fair-use limit.
- **Serve stale on error:** if Open-Meteo is failing, the API returns cached data up to **6 hours old**, marked `"stale": true` in the body and with a response header. Only when no data at all is available does it return 503.

### Resilience

- Upstream timeout: 2 seconds.
- Retries: up to 2, with backoff, only on 5xx responses and connections that could not be made. A timeout is never retried. (Changed after the slow upstream drill; the original plan also retried timeouts. See decision [0012](docs/decisions/0012-serve-stale-data-while-the-upstream-is-failing.md).)
- While the last upstream call has failed, a lookup with stale data gets it at once, and the upstream is tried in the background, one refresh per district at a time.
- Circuit breaker: opens when more than half of the upstream calls in the last 30 s failed (with at least 3 calls), so the API stops waiting on a dead dependency and answers from the cache straight away. It tries again after 30 s.

### Errors

| Status | When |
|---|---|
| 404 | Unknown district |
| 400 | Invalid `days` value |
| 503 | Open-Meteo unavailable and no cached data, fresh or stale |
| 500 | Unexpected error (should not happen; counted against the SLO) |

### Metrics

- Ballerina's built-in observability, with the Prometheus extension (`import ballerinax/prometheus as _;`) and metrics turned on in `Config.toml`. Metrics are served on port 9797 at `/metrics`.
- Custom metrics (Ballerina `observe` module): cache hits and misses, stale responses served, upstream calls by outcome, and circuit breaker state if Ballerina exposes it.

### Configuration

Upstream base URL, cache times, timeouts, retry and circuit breaker settings all come from configuration (`Config.toml` or environment variables), not code. This is what lets staging point at Toxiproxy.

### Tests

`bal test` runs:

- unit tests for district lookup, input checks and cache behaviour (fresh, stale, expired)
- service tests against a mocked Open-Meteo, including timeouts and 5xx responses

## 6. Platform: OpenRiti

- **Version:** v1.3.4, the current docs default. The project renames to OpenRiti from v1.4.0, so v1.3.x commands, Helm charts and hostnames still say `openchoreo`.
- **Install:** k3d, with `--with-build --with-observability`.
- **Planes:**
  - control plane
  - data plane (where the service runs)
  - build plane (Argo Workflows; build types include `ballerina-buildpack`)
  - observability plane (OpenSearch for logs and traces, Prometheus for metrics, OpenTelemetry)
- **Portal:** Backstage-based. It shows historical CPU, memory and network use, logs, traces and alerts per component.
- **Model:** one project, `kalaguna`, with one service component, `forecast-api`, built from this repo's `forecast-api/` folder with the Ballerina buildpack.
- **Environments:** development, then staging, then production, promoted by hand.
  - development: every build lands here
  - staging: load tests and failure drills (Toxiproxy and a stub)
  - production: real Open-Meteo, light traffic only
- **Requirements (from the k3d guide):** Docker v26+ with 8 GB RAM and 4 CPUs, k3d v5.8+, kubectl v1.34+, Helm v3.12+.

### Running it on Windows (WSL2)

OpenRiti's docs don't cover Windows or WSL, and they warn that Docker Desktop may cause problems. The plan:

- Run everything inside WSL2 Debian with Docker Engine installed there directly, not through Docker Desktop.
- Raise WSL's memory limit in `%UserProfile%\.wslconfig` (the default is half the machine's RAM, about 7.7 GB here):

  ```ini
  [wsl2]
  memory=9GB
  processors=14
  ```

*Changed during the project.* The plan said 10 GB and 8 processors. At 10 GB, Windows on this 15.4 GB laptop ran short of memory, paged out WSL's memory and stalled the whole cluster. That was the cause of every restart storm. 9 GB leaves Windows enough, as long as large Windows programs are kept in check. The [runbook](docs/runbook.md#cluster-under-stress) has the signs and checks.

Also needed, and not in OpenRiti's docs:
- an inotify instance limit of 512
- a WSL session kept open, or WSL stops the cluster
- restarting only with k3d, after cleaning the node's log if WSL stopped on its own

They are in [docs/day-1-test-run.md](docs/day-1-test-run.md) and the [runbook](docs/runbook.md#the-cluster-restarted-on-its-own). They are worth contributing to OpenRiti's docs.

## 7. Monitoring: Prometheus and Grafana

### Prometheus

- Use OpenRiti's own Prometheus rather than running a second one.
- How it picks up the service's `/metrics` (ServiceMonitor, PodMonitor or scrape config) is confirmed in the day-1 test run.
- Recording rules turn raw metrics into SLIs, so dashboards and alerts stay fast and consistent.

### SLIs

- **Availability:** share of requests that did not fail with a 5xx. 4xx responses count as good, because they are the client's mistake.
- **Latency:** share of requests answered in under 500 ms. This needs a histogram or a counter of slow requests. If Ballerina only exports percentiles, add a custom counter.

### SLOs

| SLO | Target | Window | Error budget |
|---|---|---|---|
| Availability | 99.5% of requests succeed | 30 days, rolling | 0.5% of requests (about 3 h 36 min of full outage a month) |
| Latency | 95% of requests under 500 ms | 30 days, rolling | 5% of requests may be slower |

### Burn-rate alerts

These use the multi-window, multi-burn-rate method from the Google SRE Workbook:

| Severity | Burn rate | Long window | Short window | Meaning | Availability threshold |
|---|---|---|---|---|---|
| Page | 14.4× | 1 hour | 5 minutes | 2% of the monthly budget gone in 1 hour | error rate above 7.2% |
| Ticket | 6× | 6 hours | 30 minutes | 5% of the monthly budget gone in 6 hours | error rate above 3% |

An alert fires only when **both** windows are over the threshold. The long window shows the problem is real; the short window shows it is still happening, so alerts clear quickly after recovery.

### Grafana

- **Install:** the Grafana Helm chart in its own namespace, with OpenRiti's Prometheus as the data source. The admin password comes from a Kubernetes Secret.
- **Dashboards as code:** JSON in `platform/grafana/dashboards/`, loaded automatically. Nobody edits dashboards by hand in the UI.
  1. **Service overview:** request rate, error rate by status, p50/p95/p99 response time, per environment
  2. **SLOs:** SLI against target, error budget left over 30 days, current burn rates (1 h and 6 h)
  3. **Upstream:** Open-Meteo calls, latency and failures, retries, circuit breaker state, cache hit ratio, stale responses
  4. **Resources:** CPU and memory per pod
- **Alerting:** Grafana alerting with a Discord contact point. The webhook URL is stored in a Kubernetes Secret, never in Git. OpenRiti's own alert rules (`observability-alert-rule`) are compared in the test run; burn-rate rules are likely to need Grafana or Prometheus rules.

## 8. Load and failure testing

### Why staging uses a stub

Toxiproxy works at the TCP level. HTTPS to Open-Meteo through it would fail the certificate's hostname check, and load tests must not send traffic to Open-Meteo anyway. So in staging, `forecast-api` points at Toxiproxy, which forwards to a small **stub** that serves recorded Open-Meteo responses over plain HTTP inside the cluster. Production calls Open-Meteo directly.

### Load (k6)

- **Steady:** about 20 requests a second for 15 minutes, spread across districts and endpoints.
- **Spike:** a short jump to 10× that, to see response times and CPU change.
- Each run's results are saved with the date and the image version.

### Failure drills (staging)

Each drill has an expected result written down before it runs, and what actually happened afterwards, in `docs/drills/`.

| Drill | What's done | Expected |
|---|---|---|
| Slow upstream | Toxiproxy adds 3 s of latency | Timeouts, retries, circuit breaker opens; API answers from cache and stays fast; upstream panel shows failures |
| Upstream outage | Toxiproxy cuts the connection for longer than the stale limit (shortened in staging) | Stale data first, then 503s; availability burn rate climbs; page alert in Discord within minutes |
| Recovery | Connection restored | Circuit breaker closes, errors stop, alert resolves |
| Pod loss | Delete a `forecast-api` pod (2 replicas) | Kubernetes replaces it; little or no error spike |

## 9. CI/CD and Git workflow

### Who does what

- **OpenRiti** builds images and deploys and promotes them.
- **GitHub Actions** checks every pull request before it reaches `develop`:
  - Ballerina: `bal build`, `bal test`
  - Prometheus rules: `promtool check rules`
  - Kubernetes manifests: `kubeconform`
  - Grafana dashboards: JSON validity
  - Terraform: `terraform fmt -check`, `terraform validate`
  - Shell scripts and workflows: ShellCheck, actionlint
- **GitHub Actions** also deploys and destroys the AWS proof, and delivers new versions to it, signing in to AWS with OIDC (decision 0015). The laptop cluster cannot be reached from GitHub, so builds there are started by hand.
  - k6 scripts: `k6 inspect`
- **Stretch:** a manual end-to-end workflow that installs OpenRiti with k3d on a GitHub-hosted runner, deploys the service, runs a smoke test and a short k6 run.

### Git workflow: GitFlow

| Branch | Purpose |
|---|---|
| `main` | Released versions only. Every merge is tagged (`v0.1.0`, `v0.2.0`, …). |
| `develop` | Integration branch and default branch. Everything lands here first. |
| `feature/<name>` | One piece of work, branched from `develop`, merged back by pull request |
| `release/<version>` | Final checks and version bump, merged to `main` (tagged) and back to `develop` |
| `hotfix/<name>` | Urgent fix from `main`, merged to `main` (tagged) and back to `develop` |

- No direct pushes to `main` or `develop`; everything goes through a pull request.
- Commits are small, with a descriptive conventional subject (`feat:`, `fix:`, `docs:`, `ci:`, `chore:`, `test:`, `refactor:`) and a body explaining what changed and why.

## 10. Planned repository layout

```
Kalaguna/
├── forecast-api/              Ballerina service
│   ├── Ballerina.toml
│   ├── Config.toml            local defaults only; no secrets
│   ├── *.bal
│   ├── data/districts.json
│   └── tests/
├── platform/
│   ├── openriti/              project, component and environment definitions
│   ├── prometheus/            recording rules, alert rules, scrape config if needed
│   ├── grafana/               Helm values, dashboards (JSON), alerting, contact points
│   └── drills/                Toxiproxy and stub manifests
├── load/                      k6 scripts
├── infra/aws/                 Terraform for the proof deployment
├── infra/aws-bootstrap/       one-time AWS setup for the pipeline (state bucket, OIDC, roles)
├── scripts/                   setup.sh, teardown.sh, drill helpers
├── docs/
│   ├── architecture.md
│   ├── runbook.md             what to do when each alert fires
│   ├── decisions/             architecture decision records
│   └── drills/                drill plans and results
├── .github/workflows/         ci.yml; aws.yml and aws-delivery.yml for the AWS proof
├── PROJECT_PLAN.md            this file
├── README.md
└── LICENSE                    Apache 2.0
```

## 11. Local setup

1. Set the WSL memory limit (section 6) and restart WSL.
2. In WSL Debian, install Docker Engine, k3d, kubectl, Helm and jq; Ballerina and k6 to run the tests; Terraform for the AWS proof.
3. Run `scripts/setup.sh --install-openriti`, which:
   - installs OpenRiti v1.3.4 on k3d with the build and observability planes, using OpenRiti's own installer, pinned and checksum-verified
   - applies Kalaguna's changes to OpenRiti's install (resource fixes, Prometheus retention, the build cache)
   - creates the OpenRiti project and component, and builds `forecast-api` once
   - adds the ServiceMonitor, SLO rules, alerts and the Discord route, asking for the webhook URL without echoing it
   - installs Grafana and its dashboards
   - deploys Toxiproxy and the stub to staging, and promotes `forecast-api` to staging and production
   - checks every environment answers, and prints the portal, Grafana and API URLs
4. `scripts/teardown.sh` deletes the k3d cluster, after asking for its name.

`scripts/setup.sh` without `--install-openriti` works on an existing install. It is safe to run again, and it never promotes on a re-run. Decision [0013](docs/decisions/0013-one-setup-script-on-top-of-openriti-s-installer.md) explains the design.

## 12. AWS proof deployment

### Purpose

Run the same setup on AWS for one evening, capture the proof, record the demo video, then destroy everything.

### Design

- **Region:** ap-south-1 (Mumbai).
- **Server:** one EC2 `t3a.xlarge` (4 vCPUs, 16 GiB), Ubuntu 24.04 LTS, 50 GB gp3 disk deleted with the instance.
- **Same as local:** user data installs Docker, k3d, kubectl and Helm, then runs the same OpenRiti install and `scripts/setup.sh`.
- **Network:** a VPC with one public subnet. The security group allows only the API's public port. No SSH, no port 22.
- **Admin access:** AWS Systems Manager Session Manager port forwarding to the OpenRiti portal and Grafana. The instance has an IAM role with `AmazonSSMManagedInstanceCore`.
- **Self-destruct:** `instance_initiated_shutdown_behavior = "terminate"` and a shutdown timer of 8 hours in user data. The instance deletes itself even if `terraform destroy` is forgotten.
- **Not used:** EKS ($0.10/hour for the control plane alone, plus load balancers and a storage driver), NAT gateways, load balancers, Elastic IPs.
- **Credentials:** short-lived only. *What was chosen:* GitHub Actions signs in with OIDC roles from `infra/aws-bootstrap` (decision 0015); a laptop uses an `aws login` session. No long-lived keys anywhere.
- **Optional:** a temporary DNS record for the API, removed at teardown.
- **Tags:** every resource is tagged `Project=kalaguna`.

### Cost

Mumbai on-demand prices, checked on 11 December 2026:

| Item | Price | 6-hour evening |
|---|---|---|
| `t3a.xlarge` | $0.0986/hour | $0.59 |
| CPU credits above baseline (builds) | up to $0.05 per vCPU-hour, so up to $0.12/hour | up to $0.72 |
| 50 GB gp3 | about $0.006/hour | $0.04 |
| Public IPv4 address | $0.005/hour | $0.03 |
| VPC, subnet, security group, IAM | free | $0 |
| **Total** | | **about $0.70, at most $1.40** |

Budget cap: **$5**. With the 8-hour self-destruct, the worst case is about $1.80.

### Proof checklist

- [ ] EC2 console with the instance running (account ID blurred). *Not captured.*
- [x] `kubectl get nodes -o wide` showing the EC2 machine as the node
- [x] OpenRiti portal: `forecast-api` in production
- [x] The public API answering (`curl` and a browser)
- [x] Grafana dashboards with k6 traffic. *The load test itself failed its threshold.*
- [ ] A drill: dashboards reacting, the Discord alert firing, then resolving. *Dashboards and the ticket alert, yes; the resolve was not captured, and no page fired.*
- [x] The demo video recorded during this window. *A silent, captioned video built from captures.*
- [x] `terraform destroy` output, in the workflow run
- [ ] Cost Explorer a day later, showing the actual cost

## 13. Write-up

- **README:** what Kalaguna is, why, architecture, how to run it, and results with screenshots.
- **Runbook:** for each alert, what it means, how to check, and how to fix.
- **Decision records:** one short record per significant choice (section 17).
- **Blog post:** "OpenRiti shows CPU and memory. Here's how I added SLOs for my Ballerina service with Prometheus and Grafana."
  1. The gap in OpenRiti's built-in metrics
  2. Turning on Ballerina's metrics
  3. Getting them into OpenRiti's Prometheus
  4. SLOs and burn-rate alerts
  5. Breaking it on purpose: the outage drill
  6. What I'd do differently
- **Demo video (3–5 minutes):**
  - 0:00 What Kalaguna is
  - 0:30 Push, then OpenRiti builds it
  - 1:15 Promote to staging and production
  - 2:00 Grafana under load
  - 2:45 Cut the upstream, watch the circuit breaker, error budget and Discord alert
  - 3:45 Recovery and wrap-up

## 14. Milestones

| When | Work | Done when |
|---|---|---|
| **Day 1** | Test run: OpenRiti on k3d in WSL2, with build and observability; deploy its sample | Sample runs and its metrics show in the portal; open questions in section 16 answered or narrowed |
| **Week 1** | `forecast-api` with tests; CI; OpenRiti builds and promotes it to production | `bal test` passes in CI; the API answers in all three environments |
| **Week 2** | Metrics into Prometheus; recording rules; Grafana dashboards and alerts; k6; Toxiproxy and stub; drills | All four dashboards show live data; every drill run and written up; the page alert reaches Discord |
| **Week 3** | README, runbook, decision records; AWS proof evening; blog post; video; first release (`v1.0.0`) | Everything in section 12's checklist captured; blog post and video published |

## 15. Risks and fallbacks

| Risk | Plan |
|---|---|
| OpenRiti won't run on WSL2 | Try Docker Engine in WSL first. If it still fails, do the test run on the EC2 setup (about $0.10/hour), or fall back to plain k3d with kube-prometheus-stack and keep the same Ballerina service. |
| Not enough memory locally | Raise the WSL limit to 10 GB; turn off the build plane between builds if needed. *What happened:* the opposite. Windows ran short at 10 GB, so the limit went down to 9 GB, and k3s's own metrics were dropped from Prometheus (section 6). |
| OpenRiti's Prometheus can't scrape the service | Add a ServiceMonitor or scrape config. If that's not possible, run a separate Prometheus for the service only. Either way, document it. |
| Ballerina doesn't export latency histograms | Add a custom counter of requests over 500 ms for the latency SLI. |
| Open-Meteo rate limits | Cache for 15 minutes; never point load tests or drills at it. |
| AWS costs run over | 8-hour self-destruct, no NAT, load balancers or Elastic IPs, and the cost check the day after. |
| OpenRiti changes in v1.4.0 | Pin v1.3.4 for the project; note any upgrade separately. |

## 16. Open questions (answer in the day-1 test run)

1. Does OpenRiti v1.3.4 run on WSL2 with Docker Engine, and what extra steps does it need?
2. How does OpenRiti's Prometheus pick up a component's own `/metrics` endpoint?
3. How does OpenRiti expose a production endpoint on k3d, and can it be mapped to a public port on EC2?
4. Can OpenRiti's alert rules express multi-window burn-rate alerts, or do those belong in Grafana or Prometheus rules?
5. Which Ballerina version does the Ballerina buildpack in v1.3.4 support?
6. Can Toxiproxy and the stub be deployed through OpenRiti as components, or do they need plain manifests in the data plane?

**Results (11 December 2026).** Full details and evidence are in [docs/day-1-test-run.md](docs/day-1-test-run.md). In short:

1. Yes. Extra steps: a higher WSL memory limit and inotify limit, keeping a WSL session open, and restarting only with `k3d cluster start`.
2. Any ServiceMonitor is picked up, but OpenRiti's per-component NetworkPolicy blocks Prometheus from scraping. A policy change is needed (decision record in week 2). Prometheus retention is 10 days and must be raised for a 30-day SLO window.
3. Narrowed: everything goes through the data-plane gateway on port 19080 under `*.openchoreoapis.localhost`. Public access on EC2 likely needs a real gateway host; tested on the AWS evening.
4. No. OpenRiti's alert rules have one window and one threshold. Burn-rate alerts go in PrometheusRules, which OpenRiti's Prometheus loads from any namespace.
5. The buildpack installs whatever `distribution` the project's `Ballerina.toml` declares (2201.10.4 tested, with JDK 17). Newer versions get confirmed in week 1.
6. Narrowed: components can run prebuilt images, and traffic within an environment's namespace is allowed. Confirmed in week 2.

## 17. Decisions so far

| Decision | Reason |
|---|---|
| Name: **Kalaguna** | Short, memorable and local |
| Repo on the personal account | Solo project; ownership is clear at a glance |
| **OpenRiti** as the platform | Open source and free, so the evidence doesn't disappear like a 30-day cloud trial |
| **Ballerina** for the service | Second Choreo Labs product; OpenRiti builds it; metrics, retries and circuit breaker built in |
| OpenRiti's own Prometheus | Uses what the platform provides instead of a duplicate |
| No web front end | The portal, Grafana and Discord show everything; a UI would be padding |
| Open-Meteo, with a stub in staging | Free with no key; the stub keeps load and drills away from the real API |
| EC2 + k3d for AWS, not EKS | Cheaper, the same setup as local, fewer resources that can keep billing |
| GitFlow | Keeps `main` release-only and matches how teams work |
| Apache 2.0 license | The same license Ballerina and OpenRiti use |

## 18. References

- OpenRiti: https://openriti.dev
- OpenRiti on k3d: https://openriti.dev/docs/getting-started/try-it-out/on-k3d-locally/
- OpenRiti quick start: https://openriti.dev/docs/getting-started/quick-start-guide/
- OpenRiti observability: https://openriti.dev/explore/observability
- Ballerina metrics: https://ballerina.io/learn/observe-metrics
- Ballerina with Prometheus: https://ballerina.io/learn/supported-observability-tools-and-platforms/prometheus
- Open-Meteo API: https://open-meteo.com/en/docs
- Alerting on SLOs (Google SRE Workbook): https://sre.google/workbook/alerting-on-slos/
- Toxiproxy: https://github.com/Shopify/toxiproxy
- k6: https://grafana.com/docs/k6/latest/
