# Architecture decision records

One short record for each significant choice, so the reasoning is still clear after the details are forgotten.

Files are numbered in order: `0001-short-title.md`, `0002-short-title.md`, and so on. A record is not rewritten after it is accepted. If a decision changes, a new record replaces it and the old one is marked as superseded, so the history stays visible.

Each record uses this shape:

```markdown
# NNNN. Title

- Date: YYYY-MM-DD
- Status: proposed | accepted | superseded by NNNN

## Context
The problem, and the facts and constraints that shaped the choice.

## Decision
What was chosen.

## Consequences
What gets easier, what gets harder, and what was given up.
```

The decisions made during planning are listed in section 17 of [PROJECT_PLAN.md](../../PROJECT_PLAN.md); 0001 to 0006 write up the significant ones.

## Records

| No. | Decision | Date |
|---|---|---|
| [0001](0001-openriti-as-the-platform.md) | OpenRiti as the platform | 2026-12-11 |
| [0002](0002-ballerina-for-the-service.md) | Ballerina for the service | 2026-12-11 |
| [0003](0003-openriti-s-own-prometheus.md) | OpenRiti's own Prometheus for the service's metrics | 2026-12-11 |
| [0004](0004-open-meteo-with-a-stub-in-staging.md) | Open-Meteo, with a stub in staging | 2026-12-11 |
| [0005](0005-ec2-and-k3d-for-the-aws-proof.md) | EC2 and k3d for the AWS proof, not EKS | 2026-12-11 |
| [0006](0006-gitflow.md) | GitFlow | 2026-12-11 |
| [0007](0007-a-trait-opens-the-metrics-port.md) | A trait opens the metrics port to Prometheus | 2026-12-12 |
| [0008](0008-slis-from-the-service-s-own-metrics.md) | SLIs from the service's own metrics, as recording rules | 2026-12-12 |
| [0009](0009-grafana-beside-openriti.md) | Grafana in its own namespace, beside OpenRiti | 2026-12-12 |
| [0010](0010-burn-rate-alerts-through-openriti-s-alertmanager.md) | Burn-rate alerts as Prometheus rules, sent to Discord by OpenRiti's Alertmanager | 2026-12-13 |
| [0011](0011-drill-tools-as-openriti-components.md) | The stub and Toxiproxy run as OpenRiti components | 2026-12-13 |
| [0012](0012-serve-stale-data-while-the-upstream-is-failing.md) | Serve stale data at once while the upstream is failing, and never retry a timeout | 2026-12-14 |
| [0013](0013-one-setup-script-on-top-of-openriti-s-installer.md) | One setup script, on top of OpenRiti's own installer | 2026-12-14 |
| [0014](0014-public-api-through-nginx-on-port-80.md) | On AWS, nginx on port 80 makes production, and only production, public | 2026-12-14 |
| [0015](0015-deploy-the-aws-environment-from-github-actions.md) | GitHub Actions deploys the AWS environment, with OIDC and no stored keys | 2026-12-14 |
