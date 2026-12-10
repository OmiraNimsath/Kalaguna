# platform

Everything that runs around `forecast-api` on the cluster. It is kept as files in Git so the whole setup can be rebuilt from scratch and every change is reviewed in a pull request.

| Folder | Will hold | Why |
|---|---|---|
| `openriti/` | Project, component and environment definitions | OpenRiti builds, deploys and promotes the service from these |
| `prometheus/` | Recording rules, alert rules, and scrape config if needed | Turns raw request metrics into SLIs that dashboards and alerts share |
| `grafana/` | Helm values, dashboards as JSON, alerting and contact points | Dashboards are code, so nobody edits them by hand in the UI |
| `drills/` | Toxiproxy and stub manifests | Makes the failure drills in staging repeatable |

Each subfolder is added when its part is built.

Secrets such as the Discord webhook URL and the Grafana admin password are created as Kubernetes Secrets at setup time. They are never stored here.
