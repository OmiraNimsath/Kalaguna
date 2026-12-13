# Drill: slow upstream

## Before the drill

*Written on 2026-12-14, before the drill was run.*

### What is done

```bash
scripts/drill.sh slow-upstream
```

1. Three minutes of normal traffic, so every cache entry is warm.
2. `scripts/toxiproxy.sh latency 3000`: Toxiproxy holds every upstream response for 3 seconds, longer than the 2-second timeout.
3. Three minutes later, `scripts/toxiproxy.sh clear` removes the delay.
4. Three more minutes of traffic, to watch the recovery.

The delay lasts 3 minutes so that cached data never passes the 300-second stale limit. Entries are at most about 70 seconds old when the delay starts, so at most about 4 minutes old when it ends. This drill shows the cache covering for a slow upstream. Running out of cached data is the [outage drill](upstream-outage.md).

### Expected

**Requests**
- Lookups answered from fresh cache are not affected and stay fast (around 10 ms).
- The first lookups that need the upstream time out on all three attempts. That takes about 7.4 seconds. They are then answered with the cached copy: status 200, `"stale": true` and `X-Data-Stale: true`.
- No 5xx responses.

**Circuit breaker**
- On each pod, the breaker opens within about 30 seconds, once more than half of the calls in its window have failed.
- After that, lookups skip the upstream and get stale data at once.
- About every 30 seconds, one trial call goes through, times out (about 7.4 seconds for that one request) and opens the breaker again.

**Dashboards (forecast-api: upstream)**
- *Upstream calls per second by outcome:* `timeout` first, then mostly `circuit_open`.
- *Circuit breaker state by pod:* both pods at 2 (open).
- *Cache lookups and stale responses:* stale responses climb.
- *Cache hit ratio* falls to near zero within about a minute. A lookup of an entry older than 60 seconds counts as a miss, even when stale data then answers it.

**SLOs and alerts**
- Availability is unchanged.
- Latency: only the requests that waited for a timeout are slow. That is a few percent of requests during the delay, close to the 5% the latency SLO allows.
- No alert fires. The latency page needs more than 72% of requests to be slow.

**After `clear`**
- Within about 30 seconds, a trial call succeeds and the breaker closes.
- Each district's entry is refreshed the next time it is asked for, so stale answers stop within about a minute.

## After the drill

*To be filled in from the drill's results file.*
