# platform

Everything that runs around `forecast-api` on the cluster. It is kept as files in Git so the whole setup can be rebuilt from scratch and every change is reviewed in a pull request.

| Folder | Holds | Why |
|---|---|---|
| [`openriti/`](openriti/) | Project, component and environment definitions, Kalaguna's `prometheus-scrape` trait, and every change made to OpenRiti's own install | OpenRiti builds, deploys and promotes the service from these |
| [`prometheus/`](prometheus/) | The ServiceMonitor, the SLO recording rules and their promtool tests | Turns raw request metrics into SLIs that dashboards and alerts share |
| [`grafana/`](grafana/) | Helm values, dashboards as JSON, and the network policy that lets Grafana reach Prometheus | Dashboards are code, so nobody edits them by hand in the UI |
| `drills/` | Toxiproxy and stub manifests (not built yet) | Makes the failure drills in staging repeatable |

Each subfolder is added when its part is built.

Secrets such as the Discord webhook URL and the Grafana admin password are created as Kubernetes Secrets at setup time. They are never stored here.
