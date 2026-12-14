# Runbook

What to do when a Kalaguna alert fires. Each alert in Discord links to its section here.

The alerts are defined in [platform/prometheus/rules/forecast-api-slo-alerts.yaml](../platform/prometheus/rules/forecast-api-slo-alerts.yaml). They fire for staging and production only.

| Alert | Severity | Fires when |
|---|---|---|
| [ForecastApiAvailabilityBurnFast](#forecastapiavailabilityburnfast) | page | More than 7.2% of requests fail with a 5xx, over both the last hour and the last 5 minutes |
| [ForecastApiAvailabilityBurnSlow](#forecastapiavailabilityburnslow) | ticket | More than 3% fail, over both the last 6 hours and the last 30 minutes |
| [ForecastApiLatencyBurnFast](#forecastapilatencyburnfast) | page | More than 72% of requests take over 500 ms, over both the last hour and the last 5 minutes |
| [ForecastApiLatencyBurnSlow](#forecastapilatencyburnslow) | ticket | More than 30% take over 500 ms, over both the last 6 hours and the last 30 minutes |
| [ForecastApiDown](#forecastapidown) | page | Prometheus cannot scrape any `forecast-api` pod in an environment for 3 minutes |

A **page** means the 30-day error budget would be gone in about 2 days at this rate: look now. A **ticket** means about 5 days: look today. While a page fires, the ticket for the same SLO and environment is held back. Burn-rate alerts also need at least one request a minute on average, so a single failure on an idle environment does not page.

## Where to look

| What | Where |
|---|---|
| SLOs, burn rates, budget left | Grafana, **forecast-api: SLOs**: http://grafana.openchoreo.localhost:11080/d/kalaguna-slos |
| Requests, errors, response times | **forecast-api: service overview** (`/d/kalaguna-overview`) |
| Open-Meteo, retries, circuit breaker, cache | **forecast-api: upstream** (`/d/kalaguna-upstream`) |
| CPU, memory, restarts | **forecast-api: resources** (`/d/kalaguna-resources`) |
| Builds, deployments, logs | OpenRiti portal: http://openchoreo.localhost:8080 |

Set the dashboard's **Environment** selector to the environment named in the alert.

Pods and logs from the command line:

```bash
kubectl get pods -A -l openchoreo.dev/component=forecast-api
kubectl logs -n <namespace> <pod> --tail=50
```

## ForecastApiAvailabilityBurnFast

More than 7.2% of API requests are failing with a 5xx, over the last hour and still over the last 5 minutes.

1. **Which requests fail?** On the service overview, *Responses per second by status class* shows whether the 5xx share is steady or rising, and *Requests per second by route* shows which route carries it.
2. **Is it the upstream?** forecast-api answers 503 when Open-Meteo fails and there is no cached data, or only data older than the stale limit. On the upstream dashboard, check *Upstream calls per second by outcome*, the circuit breaker, and *Cache lookups and stale responses*. In staging, the upstream is Toxiproxy in front of a stub: check that no toxic was left on from a drill (see [Toxiproxy](#toxiproxy-in-staging)).
3. **Is it a new release?** Compare when the errors started with the last promotion: `kubectl get releasebinding forecast-api-<environment> -o jsonpath='{.spec.releaseName}'`. If the errors started with it, [roll back](#rolling-back-a-release).
4. **Are pods restarting?** The resources dashboard shows restarts and memory against the limit. An OOMKilled container shows in `kubectl get pod <pod> -o jsonpath='{.status.containerStatuses[0].lastState}'`. A restart also empties that pod's cache. If the upstream is failing at the same time, the restarted pod has no stale data to fall back on and answers 503 until the upstream recovers, while the other pod keeps serving stale data.

The alert clears about 5 minutes after the errors stop.

## ForecastApiAvailabilityBurnSlow

More than 3% of requests are failing, over the last 6 hours and still over the last 30 minutes. Not urgent enough to page, but at this rate the month's budget is gone in about 5 days.

Follow the same steps as for the fast burn. Slow burns are often a partial problem: one route, one district, intermittent upstream errors, or one pod out of two misbehaving. *Server errors as a share of requests* on the service overview over the last 6 hours shows whether it is steady or comes in bursts.

## ForecastApiLatencyBurnFast

More than 72% of requests take longer than 500 ms, over the last hour and the last 5 minutes.

1. **Is the upstream slow?** On the upstream dashboard, *Upstream response time* and *Retries per second*. A slow Open-Meteo makes the first requests wait for one 2-second timeout (timeouts are not retried). From the first failure on, requests with cached data are answered from it at once, and the upstream is tried in the background. In staging, check for a latency toxic on Toxiproxy.
2. **Is the cache working?** A low *Cache hit ratio* means most requests wait for Open-Meteo.
3. **Are the pods short of CPU?** On the resources dashboard, *CPU throttling per pod* near 100% and CPU at its limit mean the pods are saturated. Scaling out is a change to `platform/openriti/environments/<environment>.yaml`, applied with `kubectl apply -f`.

## ForecastApiLatencyBurnSlow

More than 30% of requests are slower than 500 ms over 6 hours and 30 minutes. Same checks as the fast latency burn; look for a gradual cause such as steady throttling or a falling cache hit ratio.

## ForecastApiDown

Prometheus has not been able to scrape any `forecast-api` pod in the environment for 3 minutes, or there is no pod to scrape at all. The burn-rate alerts cannot see this: they count only requests the service answers.

1. `kubectl get pods -A -l openchoreo.dev/component=forecast-api` - are the pods there, running and ready?
2. If they are crash-looping, read the previous container's log: `kubectl logs -n <namespace> <pod> --previous`.
3. If they are running and ready but still not scraped, check the NetworkPolicy that lets Prometheus in: `kubectl get networkpolicy -n <namespace>` should list one ending in `-metrics`, created by the `prometheus-scrape` trait.
4. If the whole cluster is struggling, see [Cluster under stress](#cluster-under-stress).

## Building a new version

GitHub cannot reach a cluster on a laptop, so merging into `develop` does not start a build. Once a change is merged, start one by hand with `scripts/build.sh`. It builds from `develop`, waits for the build, and waits until development runs the new release. On the AWS environment, a push to `develop` does this by itself ([infra/aws/README.md](../infra/aws/README.md#delivering-new-versions)).

What `scripts/build.sh` does, step by step: it creates a WorkflowRun from the component's own workflow settings, the same thing `scripts/setup.sh` does for the first build:

```bash
run="forecast-api-$(date -u +%Y%m%d%H%M%S)"
kubectl get component forecast-api -n default -o json |
  jq --arg name "$run" '{apiVersion: "openchoreo.dev/v1alpha1", kind: "WorkflowRun",
    metadata: {name: $name, namespace: "default",
      labels: {"openchoreo.dev/project": "kalaguna", "openchoreo.dev/component": "forecast-api"}},
    spec: {workflow: .spec.workflow}}' |
  kubectl apply -f -
```

Follow it in Argo Workflows at http://localhost:10081, or wait for it and print whether it succeeded:

```bash
kubectl wait workflowrun "$run" -n default --for=condition=WorkflowCompleted --timeout=40m
kubectl get workflowrun "$run" -n default \
  -o jsonpath='{.status.conditions[?(@.type=="WorkflowSucceeded")].status}{"\n"}'
```

With the build cache, a build of a new commit took about 4 to 5 minutes and downloaded about 44 MB. When it succeeds, OpenRiti records a new ComponentRelease. The component has `autoDeploy: true`, so development moves to it straight away:

```bash
kubectl get releasebinding forecast-api-development -n default -o jsonpath='{.spec.releaseName}{"\n"}'
```

Check development, then promote the same release with `scripts/promote.sh staging` and `scripts/promote.sh production`.

- **Start a build only when the cluster is calm.** A build is the heaviest thing the cluster does, and on a laptop that is already short of memory it can tip the cluster into the stalls in [Cluster under stress](#cluster-under-stress). Check first that `uptime` shows a load well below the CPU count.
- **Never delete WorkflowRuns while a build runs.** Deleting finished runs during a build, on a node near its memory limit, once restarted every pod in the cluster. Leave finished runs in place.
- **The image tag is the commit.** Building the same commit again reuses its tag. Development still gets the new image, because it pulls on every start ([platform/openriti/README.md](../platform/openriti/README.md)).

## Rolling back a release

Each environment runs one ComponentRelease: an image and a config snapshot. To go back to an earlier one, list them, newest last:

```bash
kubectl get componentreleases -n default -o json |
  jq -r '.items[] | select(.spec.owner.componentName=="forecast-api")
         | "\(.metadata.creationTimestamp)  \(.metadata.name)  \(.spec.workload.container.image)"' | sort
```

Then point the environment's binding at the release you want, keeping the environment's own settings:

```bash
kubectl create --dry-run=client -o json -f platform/openriti/environments/production.yaml |
  jq --arg release forecast-api-<hash> '.spec.releaseName = $release' |
  kubectl apply -f -
```

Nothing is rebuilt. Fix the cause on a branch, and promote the fixed release with `scripts/promote.sh` once it is in development.

## Silencing an alert

During planned work, silence an alert in Alertmanager rather than editing rules:

```bash
kubectl port-forward -n openchoreo-observability-plane svc/openchoreo-observability-alertmanager 9093:9093
```

Then open http://localhost:9093, choose **New Silence**, and match on `alertname` and `environment`. Give it an end time and a comment.

## Toxiproxy in staging

Staging's forecast-api calls a stub of Open-Meteo through Toxiproxy, so the failure drills can make it slow or cut it off. If staging alerts and no drill is running, check for leftover toxics and remove them. The commands are in [platform/drills/README.md](../platform/drills/README.md).

`scripts/drill.sh` removes its toxics on any exit, even when it is interrupted. A leftover toxic means someone ran `scripts/toxiproxy.sh` by hand. The drills, and what each one showed, are in [docs/drills/](drills/README.md).

## Cluster under stress

On a laptop, the whole k3d cluster sometimes slows down. Many pods then restart at once, which makes every environment's alerts fire together. Signs: `uptime` shows a load far above the CPU count, `kubectl` is slow to answer, and pods across OpenRiti's namespaces are restarting.

The usual cause is that Windows has run out of memory and is paging out WSL's memory, which stalls the whole VM: k3s's datastore queries took up to 21 s, liveness probes failed everywhere, and pods restarted together. Check from PowerShell:

```powershell
(Get-Counter '\Memory\Pages/sec').CounterSamples.CookedValue   # thousands means trouble
Get-Process vmmemWSL | Select-Object WorkingSet64, PrivateMemorySize64
```

A private size far above the working set means much of WSL is paged out. Closing large apps on Windows helps at once; the lasting fix was a lower `memory=` in `%UserProfile%\.wslconfig` (9 GB on a 15.4 GB laptop), so Windows always keeps enough for itself.

- Wait for it to calm down before changing anything; deleting objects or starting a build adds load.
- Pods left in `CrashLoopBackOff` afterwards can be restarted with `kubectl delete pod`.
- If WSL stopped and came back, see the next section.

## The cluster restarted on its own

WSL stops Debian when no terminal or program is using it, so keep one open while the cluster should run (`wsl.exe -d Debian -- sleep infinity` works). When WSL starts again, Docker restarts the cluster's node container by itself, and two things break:

- **`host.k3d.internal` is missing from the cluster's DNS.** k3d adds it only when k3d starts the cluster. Builds then fail with `lookup host.k3d.internal: no such host`, and images cannot be pulled from the cluster's registry.
- **The node's log can end in NUL bytes,** from a write cut off by the stop. `k3d cluster start` reads that log to see when k3s is up, so it hangs at "Injecting records".

The fix is to restart the cluster with k3d, after cleaning the log:

```bash
k3d cluster stop openchoreo
f=$(docker inspect -f '{{.LogPath}}' k3d-openchoreo-server-0)
sudo sh -c "tr -d '\000' < $f > $f.clean && cat $f.clean > $f && rm $f.clean"
k3d cluster start openchoreo
kubectl get configmap coredns -n kube-system -o jsonpath='{.data.NodeHosts}' | grep host.k3d.internal
```

Give the pods two to five minutes to become ready. The last command should print one line. On 2026-12-14 the log had 793 NUL bytes, and the clean start took 24 s.

## Repairing a drifted setup

If a Helm upgrade failed halfway, or a resource was changed by hand, run setup again:

```bash
scripts/setup.sh
```

It applies everything from the repository again and changes nothing that already matches. It never promotes a release on a re-run. To start again from nothing, `scripts/teardown.sh` deletes the cluster, after you type its name, and `scripts/setup.sh --install-openriti` builds everything again.

## Setting the Discord webhook

Alerts go to Discord through OpenRiti's Alertmanager. The webhook URL is a secret and lives only in the Kubernetes Secret `kalaguna-discord-webhook`. `scripts/setup.sh` asks for it when the Secret is missing. To set or change it by hand, run this and paste the URL when asked. It is not echoed, saved in the shell history, or shown in a process list:

```bash
read -rs -p "Discord webhook URL: " url && echo &&
printf '%s' "$url" |
  kubectl create secret generic kalaguna-discord-webhook -n openchoreo-observability-plane \
    --from-file=url=/dev/stdin --dry-run=client -o yaml |
  kubectl apply -f - && unset url
```

To get a webhook URL in Discord: **Server Settings → Integrations → Webhooks → New Webhook**, pick the channel, then **Copy Webhook URL**. Anyone with the URL can post to that channel, so never put it in a file, a chat or a commit.

Alertmanager picks up the change within about a minute. Then send a test.

## Testing the alert route

```bash
scripts/test-alert.sh
```

It sends a warning called `KalagunaTestAlert` through the same route and receiver as the real alerts, and resolves it a minute later. Expect a **Firing** message within about 30 seconds and a **Resolved** message within about 5 minutes. If nothing arrives, check Alertmanager's log:

```bash
kubectl logs -n openchoreo-observability-plane alertmanager-openchoreo-observability-0 -c alertmanager --tail=20
```
