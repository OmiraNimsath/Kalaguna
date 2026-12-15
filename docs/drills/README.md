# Failure drills

Each drill gets one file, written in two halves:

1. **Before the drill:** what will be done, and what is expected to happen to the API, the dashboards and the alerts.
2. **After the drill:** what actually happened, with timestamps, and any difference from the expectation.

The expectation is written first, so the result cannot be bent to fit it afterwards. A difference between the two is a finding, not a failure.

| Drill | What's done | File |
|---|---|---|
| Slow upstream | Toxiproxy adds 3 s to every upstream response for 3 minutes | [slow-upstream.md](slow-upstream.md) |
| Upstream outage | Toxiproxy refuses every upstream connection for 8 minutes, longer than staging's stale limit | [upstream-outage.md](upstream-outage.md) |
| Recovery | The connection comes back at the end of the outage drill | [recovery.md](recovery.md) |
| Pod loss | One of the two `forecast-api` pods is deleted | [pod-loss.md](pod-loss.md) |

All drills run in staging. The plan behind them is section 8 of [PROJECT_PLAN.md](../../PROJECT_PLAN.md).

## Results, 2026-12-13

All four drills were run on 2026-12-13 against release `forecast-api-5456f95d57`. No container restarted anywhere in the cluster during any of them.

| Drill | Requests | Failed | What happened |
|---|---|---|---|
| Slow upstream | 2,701 | 1 | Stale cache answered every request during the 3-minute delay. 9.5% of requests in the delay waited about 7.4 s. One 503 came just after the delay ended. No alert |
| Upstream outage | 7,501 | 1,037 | No user saw an error for the first 3 minutes. Then the cache ran out and about 85% of requests failed. Ticket alert after about 5 m 50 s, page after about 7 m 30 s |
| Recovery | (same run) | | 503s stopped 23 s after the connection came back. The page resolved after about 5 minutes and the ticket after about 30 |
| Pod loss | 2,401 | 0 | The replacement pod was ready 11 s after the delete. No request failed |

What the drills found, in order of importance:

1. **The circuit breaker lets a burst of calls through at each reset, not one** ([slow upstream, finding 1](slow-upstream.md#finding-1-each-breaker-reset-lets-a-burst-of-calls-through-not-one)). While one trial call waits, about every other new lookup becomes another trial. Each one waits the full 7.4 s against a slow upstream.

   **Fixed** in decision [0012](../decisions/0012-serve-stale-data-while-the-upstream-is-failing.md): stale data is served at once with one background refresh, and timeouts are not retried. In the clean part of the rerun, the share of slow requests fell from 11% to 1.3%, and the slowest from 7.4 s to 2.1 s ([after the fix](slow-upstream.md#after-the-fix)).
2. **SLO alerts stay quiet while the cache covers an upstream outage** ([outage, findings](upstream-outage.md#findings)). That is correct for paging. With production's 6-hour stale limit, though, an outage could go unalerted for hours. An upstream warning alert is worth considering.
3. **The breaker's 30-second reset also delays recovery** ([slow upstream, finding 2](slow-upstream.md#finding-2-a-503-after-the-upstream-had-recovered)). Requests can still fail for up to 30 s after the upstream is back, if their cached data runs out in that time.
4. **Low traffic changes alert order.** Staging only gets traffic during tests, so the ticket alert came before the page. Production, with steady traffic, would page first.
5. **A pod that restarts during an upstream problem has no cache to fall back on.** The cache lives in each pod's memory. In the first rerun after the fix, a laptop stall restarted a staging pod as the slow upstream began, and it answered 503 until the delay ended. That set off a real page in Discord. A shared cache would survive restarts; for now it is a known limit ([architecture](../architecture.md#known-limits)).

## Results on AWS, 2026-12-15

Only the outage drill (with its recovery half) was run on the AWS instance, against release `forecast-api-9d7fb9f4d`. No container restarted during it. The timeline is in [results/2026-12-15T0027Z-outage.md](results/2026-12-15T0027Z-outage.md). The slow upstream and pod loss drills were not run there.

| Requests | Failed | What happened |
|---|---|---|
| 7,501 | 992 (13.2%) | No errors for about 3 minutes 30 seconds after the cut. Then the cache ran out and requests got 503. Ticket alert after about 8 minutes. **No page alert.** 503s stopped within 20 seconds of the upstream returning |

**Why no page alert.** A 15-minute load test had finished just before the drill. Its successful requests were still inside the 1-hour window, so the 1-hour burn rate peaked at about 9, below the page threshold of 14.4. The rule worked as written. It does mean that an outage soon after heavy traffic pages late or not at all, while the 5-minute burn rate was above 140.

The ticket alert was still firing when the record ended, 13 minutes after the upstream returned.

## How a drill runs

```bash
scripts/drill.sh slow-upstream   # about 9 minutes
scripts/drill.sh outage          # about 25 minutes; the recovery drill is its second half
scripts/drill.sh pod-loss        # about 8 minutes
```

[scripts/drill.sh](../../scripts/drill.sh):

1. checks that staging is healthy and Toxiproxy has no toxics
2. starts light background traffic ([load/drill.js](../../load/drill.js)) and lets it run normally for a few minutes
3. breaks one thing, puts it back, and keeps watching
4. writes a timeline to `results/<start time>-<drill>.md`, one row every 30 seconds:
   - what clients saw, from k6: requests, failures, stale answers and slow answers
   - what the service counted and what alerted, from Prometheus

If the script stops early, it removes any toxics on its way out, so staging is never left broken.

The timeline covers both sides because they can differ. The SLIs count requests the service answers. A request that fails at the gateway, before it reaches a pod, shows up in k6's numbers but never in the SLIs.

## What staging looks like during a drill

These numbers decide the expected results. They come from staging's settings ([platform/openriti/environments/staging.yaml](../../platform/openriti/environments/staging.yaml)) and the service's defaults ([forecast-api/config.bal](../../forecast-api/config.bal)).

**Pods.** Two `forecast-api` pods, each with its own in-memory cache and its own circuit breaker.

**Cache.**
- Weather is fresh for 60 seconds. When the upstream fails, cached weather is served as stale until it is 300 seconds old.
- Production uses 15 minutes and 6 hours. Staging shortens both so a drill shows each stage within minutes.

**A failing upstream call.**
- Each attempt has a 2-second timeout. A failed call is retried twice.
- The waits between attempts are 0.2, 0.4 and 0.8 seconds. The last wait comes after the final attempt.
- So a call that keeps timing out takes about 7.4 seconds. A call whose connection is refused takes about 1.4 seconds.

**Circuit breaker.** The breaker sits outside the retries, so one lookup counts once however many attempts it made.
- It looks at the last 30 seconds of calls and opens when more than half of them failed, with at least 3 calls.
- While it is open, lookups skip the upstream and fail at once, so the cache answers straight away.
- 30 seconds after the last failure, it lets one trial call through. If that call succeeds, the breaker closes. If it fails, the breaker opens again.

**Drill traffic.** k6 sends 5 requests a second with the load tests' mix:
- 60% current weather and 25% forecasts. These 85% need weather data.
- 10% the district list and 5% an unknown district. These never touch the upstream.

At this rate each pod is asked about each district roughly every 12 seconds. So a cached entry is refreshed within about 12 seconds of turning 60 seconds old, and entries are 0 to about 70 seconds old at any moment.

**Alerts.** Alerts go to the route in [alertmanagerconfig-discord.yaml](../../platform/prometheus/alertmanagerconfig-discord.yaml):
- the first message for a new alert after a 30-second wait
- updates and resolutions at most every 5 minutes
- a page (critical) holds back the matching ticket (warning)

Discord receives them once its webhook is set ([runbook](../runbook.md#setting-the-discord-webhook)). Until then, an in-cluster stand-in does.
