# scripts

Shell scripts for setting up, running and testing Kalaguna. They are written for bash on Linux or WSL2, and expect `kubectl` to point at the OpenRiti cluster. The repository forces LF line endings (see `.gitattributes`), so they still run when the repo is cloned on Windows. CI checks every script with ShellCheck.

## Setting up and tearing down

| Script | What it does |
|---|---|
| `setup.sh` | Sets up everything on top of OpenRiti: Kalaguna's changes to OpenRiti's install, the project and component, the first build, Prometheus rules and alerts, the Discord route, Grafana, the drill tools, and the first promotions. With `--install-openriti`, it first installs OpenRiti v1.3.4 on a new k3d cluster. Safe to run again; a re-run never promotes |
| `teardown.sh` | Deletes the k3d cluster and everything in it, after you type its name (`--yes` skips the question) |

## Releases

| Script | What it does |
|---|---|
| `build.sh` | Builds forecast-api from `develop` on the cluster, and waits until development runs the new release |
| `promote.sh <environment> [component]` | Promotes the release running in the previous environment, with the target environment's settings, and waits for the rollout |

## AWS

| Script | What it does |
|---|---|
| `aws-run.sh [timeout-seconds] < script.sh` | Runs a bash script on the AWS proof instance through Systems Manager, as root in `/opt/kalaguna`, and prints its output. Needs the AWS CLI, signed in. The GitHub Actions workflows use it to build and promote; from a laptop, it runs commands without opening a shell |

## Monitoring

| Script | What it does |
|---|---|
| `load-dashboards.sh` | Loads the dashboards in `platform/grafana/dashboards/` into Grafana |
| `check-dashboards.sh` | Checks every dashboard file (run in CI) |
| `test-rules.sh` | Checks and unit-tests the Prometheus rules with promtool (run in CI) |
| `test-alert.sh` | Sends a test alert to Discord through Alertmanager, then resolves it |

## Load tests and drills

| Script | What it does |
|---|---|
| `load-test.sh steady\|spike` | Runs a k6 load test against staging and saves the result in `load/results/` |
| `drill.sh slow-upstream\|outage\|pod-loss` | Runs a failure drill in staging and writes its timeline to `docs/drills/results/` |
| `toxiproxy.sh status\|latency <ms>\|down\|up\|clear` | Controls Toxiproxy in staging by hand |
| `deploy-drill-tools.sh` | Deploys the Open-Meteo stub and Toxiproxy to staging and points staging's forecast-api at them |
| `record-stub-responses.sh` | Records fresh Open-Meteo responses for the stub (25 requests to Open-Meteo) |
