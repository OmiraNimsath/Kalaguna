# openriti

Kalaguna's definitions for OpenRiti v1.3.4, and the changes made to OpenRiti's own k3d install so it stays healthy on a laptop.

## Kalaguna on OpenRiti

| File | What it defines |
|---|---|
| `project.yaml` | The `kalaguna` project on OpenRiti's default pipeline (development → staging → production), and one ProjectReleaseBinding per environment |
| `component.yaml` | `forecast-api` as a service: built from `develop` with the Ballerina buildpack and the build cache, deployed to development after every build, with startup, readiness and liveness probes |

Apply them in that order:

```bash
kubectl apply -f project.yaml
kubectl apply -f component.yaml
```

The ProjectReleaseBindings matter: they make OpenRiti create the project's namespace in each environment. The portal adds them when a project is created there, but applying a Project from YAML does not, and without them the first deploy failed with `namespaces "dp-default-kalaguna-development-..." not found`.

## Changes to OpenRiti's install

OpenRiti's k3d install is used as released, with these additions. Each file explains its change at the top and gives the command that applies it.

| File | Release | Change | Why |
|---|---|---|---|
| `build-cache/` | `build-cache` (Zot) | Optional build cache, with fixes | Builds downloaded about 670 MB each without it. See [build-cache/README.md](build-cache/README.md) |
| `thunder/values-resources.yaml` | `thunder` | CPU limit 200m → 1 | Each OAuth token request took about 1 s of throttled CPU. During a build the identity provider missed its 1 s probes and the build failed to get a token |
| `observability/values-metrics-prometheus.yaml` | `observability-metrics-prometheus` | Prometheus operator CPU limit 40m → 500m | It could not start within its 30 s liveness window and restarted 94 times overnight |
| `observability/values-traces-opensearch.yaml` | `observability-traces-opensearch` | OpenTelemetry collector CPU limit 100m → 500m | Same problem, 88 restarts |

Only the limits changed; requests stay as the charts set them, so the cluster reserves no extra CPU. All four use `helm upgrade --reuse-values`, so the values OpenRiti's install set are kept.
