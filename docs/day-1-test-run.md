# Day-1 test run: OpenRiti v1.3.4 on k3d in WSL2

**Date:** 11 December 2026

Before building anything, this test run checked that OpenRiti runs on the development laptop, and tried to answer the open questions in section 16 of the [project plan](../PROJECT_PLAN.md). OpenRiti was installed with its build and observability planes, two of its samples were deployed, and its Prometheus setup was inspected.

Everything below was run and observed. Where something is still unconfirmed, it says so.

## Setup

| Item | Value |
|---|---|
| Machine | Windows 11 Home, 15.4 GB RAM, 22 logical CPUs |
| WSL | 2.7.14, Debian 13 (trixie), systemd on |
| WSL limits | `memory=10GB`, `processors=8` in `.wslconfig` |
| Container runtime | Docker Engine 29.10.1 inside WSL (not Docker Desktop) |
| Tools | k3d v5.9.0, kubectl v1.36.8, Helm v3.22.2 |
| OpenRiti | v1.3.4, official `k3d-install.sh` with `--with-build --with-observability` |
| Cluster | one k3s v1.36.1 node, created from OpenRiti's k3d config |

## Results

| Check | Result |
|---|---|
| Install | Finished in 11 minutes with no errors. 45 pods running. |
| Download size | 2.8 GB for the install, then 1.1 GB for the samples and the first Ballerina build. |
| Memory | About 5.3 GiB used by the cluster with the samples running. Idle CPU under 1 core. |
| Sample from an image (`react-starter`) | Deployed to development. Answered HTTP 200 through the data-plane gateway. |
| Sample from source (`ballerina-buildpack-patient-management`) | Built by the Ballerina buildpack in 3.5 minutes, deployed to development, promoted to staging and production. All three environments answered HTTP 200. |
| CPU and memory metrics | In OpenRiti's Prometheus for both samples. |
| Request metrics (rate, errors, latency) | Not collected for either sample. This is the gap Kalaguna fills. |

The first Ballerina build failed. The cause was a DNS problem after a restart, described below. The second build, with no other changes, succeeded.

## Problems found

### 1. WSL stops the cluster when no WSL window is open

WSL shuts down the Debian instance a few seconds after the last WSL session ends. It does this even when systemd and Docker are running inside it. Docker stops, and the k3d cluster stops with it.

The install only survived because the install script itself kept a session open. The first check after it finished found the cluster down.

**Fix:** keep a WSL session open while the cluster is in use. A terminal works, or a background process:

```bash
wsl.exe -d Debian -- sleep infinity
```

### 2. Restarting the node with `docker start` breaks DNS inside the cluster

When Docker restarted, the k3s node container did not come back by itself. Starting it with `docker start` brought Kubernetes back, but builds then failed at the publish step:

```
dial tcp: lookup host.k3d.internal on 10.43.0.10:53: no such host
```

k3d adds `host.k3d.internal` to CoreDNS only when **k3d** starts the cluster. OpenRiti depends on that name in two ways. Its build plane pushes images to a registry at `host.k3d.internal:10082`. Its CoreDNS rule also rewrites every `*.openchoreo.localhost` name to `host.k3d.internal`, so the planes cannot reach the control plane without it either.

**Fix:** always restart with k3d, then give CoreDNS about a minute to reload:

```bash
k3d cluster stop openchoreo
k3d cluster start openchoreo
```

*Added on 2026-12-12:* both commands are needed after WSL has stopped on its own, too. When WSL stopped overnight, Docker's restart policy brought the node container back by itself when WSL next started, with the same broken DNS. `k3d cluster start` alone then reports the cluster as already running and changes nothing. The sign is image pulls failing with `lookup host.k3d.internal: no such host`.

That overnight stop also cut off a write to the node container's log, leaving 911 NUL bytes in the middle of the file. `k3d cluster start` reads that log to find "k3s is up and running", Docker's log reader stops at the NUL bytes, and k3d waited for over 10 minutes without injecting the DNS records. With the cluster stopped, stripping the NUL bytes fixed it, and the next start took 28 s:

```bash
f=$(docker inspect -f '{{.LogPath}}' k3d-openchoreo-server-0)
sudo sh -c "tr -d '\000' < $f > $f.clean && cat $f.clean > $f && rm $f.clean"
```

Keeping a WSL session open (problem 1) is what avoids both.

### 3. Pods take traffic before the app is listening

Right after each deploy, the sample returned HTTP 503 ("connection refused") for 20–30 seconds, then worked. OpenRiti's default `deployment/service` component type sets no readiness, liveness or startup probe, so Kubernetes marks the pod ready as soon as it starts. A Ballerina service runs on the JVM and needs a few seconds before it listens.

For Kalaguna this matters: every deploy would spend error budget. `forecast-api` needs a readiness probe on `/health/ready`.

The same type also gives each container a CPU limit of 100m and 256 MiB of memory by default. That is tight for a JVM service, and it will need per-environment overrides.

## Answers to the open questions

### 1. Does OpenRiti v1.3.4 run on WSL2 with Docker Engine?

**Yes.** OpenRiti's docs say nothing about Windows or WSL. The extra steps were:

- raise WSL's memory limit to 10 GB (the default here was 7.4 GiB, below the 8 GB the docs ask for). *Added on 2026-12-13:* on this 15.4 GB laptop, 10 GB left Windows too little, so it paged out WSL's memory and stalled the whole cluster; 9 GB with 14 processors has been stable. See "Cluster under stress" in [docs/runbook.md](runbook.md).
- raise the inotify instance limit from 128 to 512, as many pods watch files
- keep a WSL session open (problem 1)
- restart only with `k3d cluster stop` then `k3d cluster start` (problem 2)

These are worth contributing to OpenRiti's docs.

### 2. How does OpenRiti's Prometheus pick up a component's own `/metrics`?

OpenRiti's metrics module runs Prometheus v3.15.1 through the Prometheus Operator. Its settings:

| Setting | Value | Meaning |
|---|---|---|
| `serviceMonitorSelector` | `{}`, any namespace | Any ServiceMonitor anywhere is used |
| `podMonitorSelector` | label `release: observability-metrics-prometheus` | PodMonitors need that label |
| `ruleSelector` | `{}`, any namespace | Any PrometheusRule anywhere is loaded |
| Retention | 10 days, on a 10 GiB volume | Too short for a 30-day SLO window |

So a ServiceMonitor should be enough to point Prometheus at `forecast-api`. But there is a catch.

OpenRiti gives every component a NetworkPolicy. It only allows traffic from the same namespace, or from pods labelled `openchoreo.dev/system-component`. Prometheus does not carry that label, and k3s enforces NetworkPolicies. To test it, the same request was sent to the sample pod from three places:

| Request from | Result |
|---|---|
| The sample's own namespace | reachable |
| The observability namespace, no label (like Prometheus) | **blocked** |
| The observability namespace, with the `system-component` label | reachable |

**Answer:** out of the box, OpenRiti's Prometheus cannot scrape an application's own metrics endpoint. One extra piece is needed. Either:

- label the Prometheus pods as a system component, which is simple but lets Prometheus reach every port of every component, or
- add a NetworkPolicy that lets only Prometheus reach only the metrics port (9797), which is narrower.

The second is the likely choice. It gets a decision record in week 2. Retention also needs raising to at least 30 days.

### 3. How does OpenRiti expose an endpoint on k3d, and can it be made public on EC2?

All traffic enters through the data-plane gateway on port 19080. The URL depends on the component type:

| Type | URL pattern |
|---|---|
| Service | `http://<environment>-<namespace>.openchoreoapis.localhost:19080/<component>-<endpoint>/...` |
| Web application | `http://<endpoint>-<component>-<environment>-<namespace>-<hash>.openchoreoapis.localhost:19080/` |

For services, the gateway strips the `/<component>-<endpoint>` prefix and passes the rest of the path to the app unchanged.

**Narrowed, not answered.** The hostnames are under `.localhost`, which only works on the same machine. On EC2, the data plane's gateway host (set on the `ClusterDataPlane` resource) will probably need to change to a real domain, and port 19080 opened or remapped. That gets tested during the AWS proof evening.

### 4. Can OpenRiti's alert rules express multi-window burn-rate alerts?

**No.** OpenRiti's `observability-alert-rule` trait takes one window and one threshold. Its sources are logs or resource metrics (CPU, memory), and its documented channels are email and webhooks.

The underlying Prometheus stack can do it, though. Prometheus loads any PrometheusRule (see question 2), and Alertmanager accepts AlertmanagerConfig resources from any namespace. Burn-rate rules will be PrometheusRules. Alerts will go to Discord through either Alertmanager or Grafana, decided in week 2.

### 5. Which Ballerina version does the buildpack support?

The buildpack reads the `distribution` field from the project's `Ballerina.toml` and installs that version. It also picks a JDK to match. The sample declares `2201.10.4`, and the build log shows:

```
---> Detected Ballerina Version: 2201.10.4
---> Detected JRE Version: jdk-17.0.10+7
```

**Mostly answered.** Whether newer Swan Lake updates build as well will be confirmed with `forecast-api` in week 1.

### 6. Can Toxiproxy and the stub be OpenRiti components?

**Narrowed, not answered.** OpenRiti's docs show a Component that runs a prebuilt image through a Workload, which fits both Toxiproxy and the stub. The NetworkPolicy allows traffic within one environment's namespace, so `forecast-api` → Toxiproxy → stub should work inside staging. Toxiproxy needs two ports (its API and the proxy port). Workload endpoints are a map, so this is likely fine, but it is untested. It gets confirmed in week 2.

## How promotion works

- Each build produces an immutable **ComponentRelease**.
- A **ReleaseBinding** deploys one release to one environment.
- With `autoDeploy: true`, a successful build creates or updates the development binding.
- Promoting means creating a binding for the next environment with the same release name. The deployment pipeline allows development → staging → production.

The Ballerina sample was promoted this way. All three environments ran the same image tag.

## Notes for a docs contribution

- Windows/WSL2 steps: problems 1 and 2, and the limits in question 1.
- The guided install in the docs sets the Argo Workflows image to v4.0.15. The one-command script does not, so the chart default (v4.0.8) is used. Builds worked on v4.0.8.

## Still to check

- The CPU and memory charts in the OpenRiti portal itself. The data is in Prometheus, but the portal's metrics page has not been checked yet.
