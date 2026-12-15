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

Run on 2026-12-13 from 18:52:51 to 19:01:53 UTC, against release `forecast-api-5456f95d57`. Full timeline: [results/2026-12-13T1852Z-slow-upstream.md](results/2026-12-13T1852Z-slow-upstream.md). No container restarted anywhere in the cluster during the drill.

The delay ran from 18:55:52 to 18:58:53. In those 3 minutes clients sent 902 requests:
- 691 of them were answered from stale cache
- 86 (9.5%) took longer than 500 ms, each about 7.4 s
- none failed

Over the whole run, 2,701 requests had a p95 of 23 ms. One request failed, with a 503, after the delay had ended (finding 2).

| Expected | What happened |
|---|---|
| Fresh cache hits stay fast | Yes. p95 23 ms over the run |
| A lookup that times out takes about 7.4 s, then gets stale data | Yes. The slow requests took 7,423 to 7,453 ms and were answered with stale data |
| No 5xx | One 503, 24 seconds *after* the delay was removed (finding 2) |
| Breakers open within about 30 s | One pod's breaker was open within 38 s and both within 68 s, as far as the gauge shows. The gauge only updates when a lookup finishes, and Prometheus reads it every 30 s |
| While open, one trial call about every 30 s | **No.** 10 to 40 timed-out calls a minute while the breakers showed open, in bursts about every 37 s (finding 1) |
| Upstream panels: `timeout`, then mostly `circuit_open` | Yes |
| A few percent of requests slow, close to the 5% the SLO allows | **More:** 9.5% during the delay, because of finding 1. The 5-minute latency burn rate peaked at 1.3 |
| No alert | Yes |
| After `clear`, breakers close within about 30 s and stale answers stop within about a minute | Yes. Both breakers were closed 37 s after `clear`, and stale answers had stopped by 18:59:30 |

### Finding 1: each breaker reset lets a burst of calls through, not one

After its 30-second reset time, Ballerina's circuit breaker (http 2.17.5) is meant to let one trial call through. The data shows bursts instead. Between 18:58:35 and 18:58:47, 19 requests each waited about 7.4 s.

The reason is in the library's code:
- The breaker measures its reset time from the last *recorded* failure.
- A trial call that is still waiting for its timeouts has not recorded anything yet.
- So while the first trial waits, the next lookup also finds the reset time passed, and goes through as another trial. The lookup after that sees the half-open state and the last failure, and is turned away.
- So about every other lookup that arrives during the 7.4-second wait becomes a trial.

At this drill's traffic, that is about 8 to 10 requests per pod waiting 7.4 s at every reset, instead of 1.

It did not threaten availability here, because stale data answered every one of those requests. It roughly doubled the slow share. With heavier traffic, it would have spent the latency error budget faster.

Two changes would fix it. They are not made in this drill:
1. **Answer from stale data at once, and refresh in the background.** When an entry is past fresh but still servable, a request would get the cached copy immediately while one background call refreshes it. Users would never wait on a slow upstream while cached data exists, whatever the breaker does.
2. **Do not retry timeouts.** Retrying a timeout triples the wait (3 × 2 s plus 1.4 s of retry waits). A timeout usually means the upstream is overloaded, and retrying adds to the load. Retries would stay for 5xx responses and refused connections.

The breaker behaviour is also worth reporting to the Ballerina project.

### Finding 2: a 503 after the upstream had recovered

At 18:59:17, 24 seconds after the delay was removed, a request for Nuwara Eliya got a 503 in 31 ms.
- The upstream was healthy again by then, but that pod's breaker was still open. It only tries again 30 s after the last failure, and the last trials had failed at about 18:58:47.
- That pod's cached Nuwara Eliya entry had just passed the 300-second stale limit. So the request had neither fresh data, because the breaker was open, nor stale data, because it was too old.

The expectation assumed entries are at most about 70 seconds old when a drill starts. That holds on average, but traffic picks districts at random. A district one pod has not been asked about for a while can hold an older entry: this one was at least 95 seconds old when the delay started. The 3-minute delay plus the breaker's 30-second wait was enough to push it past 300 seconds.

This is an edge of staging's shortened timings rather than a service bug. Production's stale limit is 6 hours, against a 30-second breaker reset. It does show that the breaker's reset time also delays recovery: requests can fail for up to 30 seconds after the upstream is back.

## After the fix

Finding 1 led to decision [0012](../decisions/0012-serve-stale-data-while-the-upstream-is-failing.md):
- while the upstream is failing, stale data is returned at once and refreshed in the background
- timeouts are no longer retried

Release `forecast-api-6dd8bcf4d` (image `v1-1c0a3536`) has the change. It was promoted to staging, and the drill was run twice more on 2026-12-13. Both runs were disturbed by the laptop: the whole cluster stalled for a minute or more at a time, and containers across it restarted (7 in the first rerun, 22 in the second). Both results files are kept, each with a note saying what is and is not valid:
- [results/2026-12-13T2104Z-slow-upstream.md](results/2026-12-13T2104Z-slow-upstream.md)
- [results/2026-12-13T2121Z-slow-upstream.md](results/2026-12-13T2121Z-slow-upstream.md)

The only clean measurement is the first two minutes of the delay in the second rerun, from 21:24:39 to about 21:26:40. Compared with the same two minutes of the original drill:

| First 2 minutes of the 3 s delay | Requests | Slower than 500 ms | Slowest | Stale answers | 5xx |
|---|---|---|---|---|---|
| Before the fix (18:56 to 18:58) | 601 | 66 (11.0%), each about 7.4 s | 7,453 ms | 428 | 0 |
| After the fix (21:24:40 to 21:26:39) | 600 | 8 (1.3%) | 2,078 ms | 366 | 10 |

- **No request waited 7.4 s.** The slowest waited for one 2-second timeout, with no retries.
- **After the first failure, cached data came back at once.** In the 90 seconds after the first 30, only 3 of 453 requests took longer than 500 ms, and the mean was 19 ms. Before the fix, the breaker's reset bursts kept making requests wait 7.4 s, every 30 seconds or so.
- **The breaker's bursts still happen, but nobody waits for them.** While the breakers were open, the service still made 8 to 12 timed-out calls a minute, now from background refreshes.
- **The 10 503s are explained by the stall.** Both staging pods had restarted in it, about 40 seconds before the delay began, so not every district was cached yet. An uncached district's first lookup waited one timeout, found no data and returned 503, as designed when there is nothing to fall back on. The original drill started with caches that were 3 minutes warm.

Not measured cleanly: the whole 3-minute delay, and the recovery after it. Both stalls fell there. The drill is repeated on the AWS proof evening, on a machine that runs nothing else.
