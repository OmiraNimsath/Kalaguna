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

*To be filled in from the drill's results file.*
