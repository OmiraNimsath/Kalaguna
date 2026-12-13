# Drill: pod loss

## Before the drill

*Written on 2026-12-14, before the drill was run.*

### What is done

```bash
scripts/drill.sh pod-loss
```

1. Three minutes of normal traffic, with the upstream healthy.
2. One of the two staging `forecast-api` pods is deleted with `kubectl delete pod`, using the normal 30-second grace period. This is what happens to a pod when its node is drained or it is evicted.
3. Five more minutes of traffic.

### Expected

**Kubernetes**
- The Deployment creates a replacement pod at once.
- It is ready in about 20 to 40 seconds: the JVM starts, then the startup probe checks every 2 seconds and readiness every 5 seconds.
- Meanwhile the other pod takes all the traffic. 5 requests a second is far below the 200 a second the two pods handled in the [spike test](../../load/README.md).

**Requests**
- A few requests, 0 to 5, may fail at the gateway. These are requests already on the deleted pod, or sent to it before the gateway learns it is gone.
- The service never sees those requests. They show up in k6's numbers but not in the SLIs.
- The new pod starts with an empty cache, so its first lookups go to the upstream. The upstream is healthy, so this adds milliseconds, not seconds.

**Prometheus and alerts**
- The deleted pod's target disappears and the new pod's appears within about a minute.
- At least one staging target is up the whole time, so `ForecastApiDown` stays quiet. No burn-rate alert fires.

**One thing to watch**
- k3s applies network policies to a new pod a few seconds after it starts.
- If the new pod passes its readiness probe before the gateway is allowed to reach it, requests sent to it will fail until then.
- This would show up as gateway errors 20 to 60 seconds after the delete, rather than at the moment of the delete.

## After the drill

Run on 2026-12-13 from 19:04:38 to 19:12:39 UTC, against release `forecast-api-5456f95d57`. Full timeline: [results/2026-12-13T1904Z-pod-loss.md](results/2026-12-13T1904Z-pod-loss.md). No container restarted anywhere in the cluster during the drill.

**No request failed.** Clients sent 2,401 requests, with a p95 of 19 ms. Only one took longer than 500 ms.

| Expected | What happened |
|---|---|
| A replacement pod at once, ready in about 20 to 40 s | Faster. The pod was deleted at 19:07:39 and gone 3 s later. The replacement was ready at 19:07:50, 11 s after the delete |
| The other pod takes all the traffic meanwhile | Yes, with no change in response times |
| 0 to 5 requests may fail at the gateway | None did |
| The new pod's empty cache adds milliseconds | Its first requests, at 19:07:49, took 107 to 815 ms. The JVM had just started and every lookup was a cache miss. One of them was over 500 ms. From 19:07:56 on, response times were back to normal |
| The old target disappears and the new one appears within about a minute; `ForecastApiDown` stays quiet | Two staging targets were up at every 30-second step. The gap between the old pod going and the new one being ready (8 s) was shorter than Prometheus' scrape interval. No alert fired |
| Watch for gateway errors 20 to 60 s after the delete, from network policies | None. The new pod served its first requests successfully the moment it was ready |

### What this shows

- Two replicas are enough for one pod to be lost without any client seeing an error, at this traffic.
- The deleted pod shut down in 3 seconds and the gateway stopped sending it requests in time.
- The only visible cost was a handful of slower first requests on the new pod. A readiness check that also warms the JVM, or waiting a few seconds after the pod starts, would remove even that. At under one request in 2,000 slower than 500 ms, it is not worth the complexity now.
