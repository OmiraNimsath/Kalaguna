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
4. **Are pods restarting?** The resources dashboard shows restarts and memory against the limit. An OOMKilled container shows in `kubectl get pod <pod> -o jsonpath='{.status.containerStatuses[0].lastState}'`.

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
- If WSL stopped and came back, restart the cluster with `k3d cluster stop openchoreo` and `k3d cluster start openchoreo` (see [docs/day-1-test-run.md](day-1-test-run.md)).

## Setting the Discord webhook

Alerts go to Discord through OpenRiti's Alertmanager. The webhook URL is a secret and lives only in the Kubernetes Secret `kalaguna-discord-webhook`. To set or change it, run this and paste the URL when asked; it is not echoed or saved in the shell history:

```bash
read -rs -p "Discord webhook URL: " url && echo &&
kubectl create secret generic kalaguna-discord-webhook -n openchoreo-observability-plane \
  --from-literal=url="$url" --dry-run=client -o yaml |
  kubectl apply -f - && unset url
```

Alertmanager picks up the change within about a minute. Then send a test.

## Testing the alert route

```bash
scripts/test-alert.sh
```

It sends a warning called `KalagunaTestAlert` through the same route and receiver as the real alerts, and resolves it a minute later. Expect a **Firing** message within about 30 seconds and a **Resolved** message within about 5 minutes. If nothing arrives, check Alertmanager's log:

```bash
kubectl logs -n openchoreo-observability-plane alertmanager-openchoreo-observability-0 -c alertmanager --tail=20
```
