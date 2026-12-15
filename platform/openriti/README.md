# openriti

Kalaguna's definitions for OpenRiti v1.3.4, and the changes made to OpenRiti's own k3d install so it stays healthy on a laptop.

## Kalaguna on OpenRiti

| File | What it defines |
|---|---|
| `project.yaml` | The `kalaguna` project on OpenRiti's default pipeline (development → staging → production), and one ProjectReleaseBinding per environment |
| `traits/prometheus-scrape.yaml` | A ClusterTrait that lets OpenRiti's Prometheus reach a component's metrics port, in every environment |
| `component.yaml` | `forecast-api` as a service: built from `develop` with the Ballerina buildpack and the build cache, deployed to development after every build, with startup, readiness and liveness probes and the `prometheus-scrape` trait |
| `environments/development.yaml` | 1 replica, 100m/256Mi requested, 500m/512Mi limit, `imagePullPolicy: Always` |
| `environments/staging.yaml` | Sized like production, because load tests and drills run there |
| `environments/production.yaml` | 2 replicas, 200m/320Mi requested, 1 CPU/512Mi limit |

Apply them in this order. The second command adds the trait to the `allowedTraits` list of OpenRiti's `service` component type, which only accepts listed traits; running it twice changes nothing.

```bash
kubectl apply -f project.yaml
kubectl apply -f traits/prometheus-scrape.yaml
kubectl get clustercomponenttype service -o json |
  jq '.spec.allowedTraits |= ((. + [{"kind":"ClusterTrait","name":"prometheus-scrape"}]) | unique_by(.kind + "/" + .name))' |
  kubectl replace -f -
kubectl apply -f component.yaml
kubectl apply -f environments/development.yaml
```

Each build is deployed to development. To move the release running there onwards:

```bash
scripts/promote.sh staging      # development -> staging
scripts/promote.sh production   # staging -> production
```

A promotion deploys the exact release from the previous environment (same image, same config snapshot) with the target environment's settings, and waits until the rollout has finished. Nothing is rebuilt. The first promotions on 2026-12-12 took about 20 s each. At idle a pod uses about 270Mi, inside the 320Mi request; the sizes get another look after the load tests.

Development pulls its image on every start because image tags are per commit, and a rebuild of the same commit reuses the tag. Without that, the node kept running a broken image after a fixed one had been pushed under the same tag.

The ProjectReleaseBindings matter: they make OpenRiti create the project's namespace in each environment. The portal adds them when a project is created there, but applying a Project from YAML does not, and without them the first deploy failed with `namespaces "dp-default-kalaguna-development-..." not found`.

### Why a trait for the metrics port

OpenRiti gives each component a NetworkPolicy that admits pods from the component's own namespace on every endpoint port, and OpenRiti's system pods on the API port only. Prometheus runs in `openchoreo-observability-plane`, so its scrapes of port 9797 were refused. The `prometheus-scrape` trait makes OpenRiti create a second NetworkPolicy in each environment that admits only Prometheus, and only on the metrics port. OpenRiti's own policy is left alone, and the extra one follows the component through promotions and is removed with it. The choice is recorded in [docs/decisions](../../docs/decisions/).

The ServiceMonitor that tells Prometheus what to scrape is in [`platform/prometheus/`](../prometheus/), because OpenRiti's data-plane agent is not allowed to create ServiceMonitors.

## Changes to OpenRiti's install

OpenRiti's k3d install is used as released, with these additions. Each file explains its change at the top and gives the command that applies it.

| File | Release | Change | Why |
|---|---|---|---|
| `build-cache/` | `build-cache` (Zot) | Optional build cache, with fixes | Builds downloaded about 670 MB each without it. See [build-cache/README.md](build-cache/README.md) |
| `thunder/values-resources.yaml` | `thunder` | CPU limit 200m → 1 | Each OAuth token request took about 1 s of throttled CPU. During a build the identity provider missed its 1 s probes and the build failed to get a token |
| `observability/values-metrics-prometheus.yaml` | `observability-metrics-prometheus` | Prometheus operator CPU limit 40m → 500m, memory limit 60 → 256 MiB, and a 120 s liveness delay; Prometheus retention 10 → 35 days, size cap 8 → 9 GiB; container restarts added to kube-state-metrics | The operator was killed before its caches had synced, which took 45 to 90+ s, and once at its memory limit it never finished. The SLOs need 30 days of data. The resources dashboard and the pod-loss drill need restart counts |
| `observability/values-traces-opensearch.yaml` | `observability-traces-opensearch` | OpenTelemetry collector CPU limit 100m → 500m | It could not start within its 30 s liveness window: 88 restarts overnight |
| `observability/values-logs-opensearch.yaml` | `observability-logs-opensearch` | OpenSearch CPU request 1 → 250m (still no limit) | On the AWS proof's 4-vCPU instance, CPU requests reached 95% of the node and production's second pod could not be scheduled |
| (command above) | ClusterComponentType `service` | `prometheus-scrape` added to `allowedTraits` | Lets components use Kalaguna's trait |
| [`../grafana/networkpolicy-prometheus-from-grafana.yaml`](../grafana/networkpolicy-prometheus-from-grafana.yaml) | Namespace `openchoreo-observability-plane` | A NetworkPolicy that admits Grafana's pods to Prometheus on port 9090 | OpenRiti's policy there admits only pods from inside the namespace |

CPU requests stay as the charts set them, so the cluster reserves no extra CPU. The Helm changes use `helm upgrade --reuse-values`, so the values OpenRiti's install set are kept.
