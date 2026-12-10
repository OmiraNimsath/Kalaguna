# Kalaguna

A weather API for Sri Lanka's 25 districts, written in Ballerina and run on OpenRiti on Kubernetes. OpenRiti builds it and promotes it from development to staging to production. Prometheus and Grafana add request-level dashboards, SLOs and burn-rate alerts, tested with k6 load tests and failure drills.

> **Status: early work.** The plan and repository layout are in place. The service, platform configuration and monitoring are not built yet. This README describes what is planned, and it will be updated with real results and screenshots as each part is finished.

## What this project is about

[OpenRiti](https://openriti.dev) (formerly OpenChoreo) is an open-source internal developer platform. It builds services from Git, deploys them to Kubernetes, and promotes them between environments. Its portal shows each component's CPU, memory and network use, logs and traces. It does not show request rate, errors, response times or SLOs.

Kalaguna runs one real service on OpenRiti the way a platform team would, and adds the request-level monitoring that is missing:

- **forecast-api**: a small Ballerina service that serves current weather and forecasts for Sri Lanka's 25 districts, using [Open-Meteo](https://open-meteo.com) as its data source
- **OpenRiti** builds it from this repository and promotes it through development, staging and production
- **Prometheus** (OpenRiti's own) collects request metrics from Ballerina's built-in observability
- **Grafana** shows dashboards and two SLOs, and sends burn-rate alerts to Discord
- **k6** load tests and **Toxiproxy** failure drills check that the monitoring works when it matters
- **Terraform** runs the same setup on AWS for one evening to capture proof, then destroys it

The weather API is deliberately small. It is the service being run, not the point of the project.

## Planned architecture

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

In staging, `forecast-api` calls a stub through Toxiproxy instead of the real Open-Meteo. Load tests and drills never touch the free public API, and failures can be injected the same way every time.

## Planned SLOs

| SLO | Target | Window |
|---|---|---|
| Availability | 99.5% of requests do not fail with a 5xx | 30 days, rolling |
| Latency | 95% of requests answered in under 500 ms | 30 days, rolling |

4xx responses count as good requests, because they are the client's mistake. Alerts use the multi-window, multi-burn-rate method from the [Google SRE Workbook](https://sre.google/workbook/alerting-on-slos/). An alert fires only when both a long and a short window are burning the error budget too fast. This means it ignores short blips and clears soon after recovery.

## Stack

| Piece | Role |
|---|---|
| OpenRiti v1.3.4 | Builds, deploys and promotes the service |
| Kubernetes (k3d) | Runs OpenRiti and the service on one machine |
| Ballerina | Language of `forecast-api`, with built-in metrics, retries and circuit breaker |
| Prometheus | Collects metrics; recording rules turn them into SLIs |
| Grafana | Dashboards as code, SLOs and alerting |
| Toxiproxy and k6 | Failure drills and load tests |
| GitHub Actions | Checks code, rules, manifests and Terraform on every pull request |
| Terraform and AWS EC2 | Short, low-cost proof deployment |

## Repository layout

```
forecast-api/        Ballerina service
platform/            OpenRiti definitions, Prometheus rules, Grafana, drill manifests
load/                k6 load test scripts
infra/aws/           Terraform for the AWS proof deployment
scripts/             Setup, teardown and drill helpers
docs/                Architecture, runbook, decision records, drill write-ups
PROJECT_PLAN.md      The full plan: design, SLOs, milestones, risks, open questions
```

Each folder has a short README saying what will go there and why.

## Running it

Not ready yet. The setup will run OpenRiti on k3d on a single machine, and `scripts/setup.sh` will create everything else. Instructions will be added here once they have been tested end to end.

## Roadmap

- [ ] Day 1: OpenRiti on k3d with the build and observability planes, sample deployed, open questions answered
- [ ] Week 1: `forecast-api` with tests and CI, built by OpenRiti and promoted to production
- [ ] Week 2: metrics, recording rules, dashboards, alerts, load tests and failure drills
- [ ] Week 3: runbook, decision records, AWS proof deployment, blog post, demo video, `v1.0.0`

See [PROJECT_PLAN.md](PROJECT_PLAN.md) for details.

## Git workflow

This repository follows GitFlow:

- `main` holds released versions only, and every merge is tagged (`v0.1.0`, `v0.2.0`, ...)
- `develop` is the default and integration branch
- work happens on `feature/<name>` branches and merges into `develop` by pull request
- `release/<version>` and `hotfix/<name>` branches merge into `main` (tagged) and back into `develop`

Commits use conventional prefixes (`feat:`, `fix:`, `docs:`, `ci:`, `chore:`, `test:`, `refactor:`), with a body explaining what changed and why.

## Data and credits

Weather data by [Open-Meteo.com](https://open-meteo.com), licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). API responses will carry the same credit.

## License

[Apache License 2.0](LICENSE), the same license Ballerina and OpenRiti use.
