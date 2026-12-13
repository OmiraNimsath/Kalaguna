# Drill: upstream outage

## Before the drill

*Written on 2026-12-14, before the drill was run.*

### What is done

```bash
scripts/drill.sh outage
```

1. Five minutes of normal traffic.
2. `scripts/toxiproxy.sh down`: Toxiproxy stops listening, so every connection to the upstream is refused.
3. Eight minutes later, `scripts/toxiproxy.sh up` restores it. That is the [recovery drill](recovery.md).
4. Twelve more minutes of traffic, to watch the alerts resolve.

Eight minutes is longer than staging's 300-second stale limit, so the service runs out of cached data while the upstream is still down.

### Expected

**First minutes: stale data**
- A lookup that needs the upstream fails fast. The connection is refused on all three attempts, which takes about 1.4 seconds with the retry waits.
- It is then answered from the cache: status 200, `"stale": true`.
- These failures are labelled `connection_error`.
- On each pod the breaker opens within about 30 seconds. After that, stale answers come at once, apart from one trial call about every 30 seconds.
- No 5xx yet.

**About 4 minutes after the cut: 503s**
- Cached entries were 0 to about 70 seconds old at the cut, so they pass the 300-second limit between about 3 m 50 s and 5 minutes after it.
- As each district's entry expires, its weather and forecast requests return 503.
- From about 5 minutes after the cut, every weather and forecast request fails. The district list and unknown-district 404s keep working.
- At that point about 85% of the drill's requests fail.

**Pods**
- They stay ready, because `/health/ready` does not depend on the upstream.
- `ForecastApiDown` stays quiet, and the service keeps answering, quickly.

**Alerts**
- *Availability burn rate, 5 minutes:* passes 14.4 (7.2% of requests failing) within about 30 seconds of the 503s starting.
- *Availability burn rate, 1 hour:* passes 14.4 later. How much later depends on how much traffic staging had in the last hour. If about 25 minutes of drill traffic came before the cut, it takes about 2 to 3 minutes of 503s.
- So **`ForecastApiAvailabilityBurnFast` (the page) fires about 6 to 7 minutes after the cut**, and reaches Discord about 30 seconds later.
- **The ticket (`ForecastApiAvailabilityBurnSlow`) probably fires too, and may come first.** Staging only gets traffic during tests, so its 30-minute and 6-hour windows hold little more than the drills themselves. 3% failures over those windows takes only about a minute of 503s.
  - If the ticket fires more than 30 seconds before the page, its message goes out first.
  - Once the page fires, the inhibit rule holds the ticket back.
  - With steady traffic all day, as production would have, the 6-hour window would dilute a short outage, and the ticket would stay quiet.
- No latency alert. Once the breaker is open, the 503s are fast.

**Gateway**
- No 504s. The slowest request, about 1.4 seconds, is far below the gateway's timeout.

## After the drill

Run on 2026-12-13 from 19:16:40 to 19:41:44 UTC, against release `forecast-api-5456f95d57`. Full timeline: [results/2026-12-13T1916Z-outage.md](results/2026-12-13T1916Z-outage.md). No container restarted anywhere in the cluster during the drill. What happened after the connection came back is in [recovery.md](recovery.md).

The upstream was cut at 19:21:41.
- For the first 3 minutes, nobody saw an error.
- The cache ran out between 3 and 5 minutes in. After that, about 85% of requests failed with a 503.
- The ticket alert fired at about 5 m 50 s and the page at about 7 m 30 s.

| Expected | What happened |
|---|---|
| Lookups that need the upstream fail in about 1.4 s, then get stale data | Yes. The first stale answer came at 19:21:44, 3 s after the cut. The slow ones took 1,426 to 1,452 ms (one took 1,864 ms) |
| Failures labelled `connection_error` | Yes |
| Breakers open within about 30 s, then stale answers come at once | Both were open by 19:22:30, within 49 s. As in the slow upstream drill, 6 to 22 refused calls a minute still went through while they were open: the reset burst from [finding 1](slow-upstream.md#finding-1-each-breaker-reset-lets-a-burst-of-calls-through-not-one). Each cost about 1.4 s here, not 7.4 s |
| 503s start about 3 m 50 s after the cut, and every weather and forecast request fails from about 5 minutes | Close, but spread wider. The first 503 was at 19:24:47, 3 m 06 s after the cut, and the last stale answer at 19:26:37, 4 m 56 s after it. As in [finding 2](slow-upstream.md#finding-2-a-503-after-the-upstream-had-recovered), a few entries were older than the 70 s assumed |
| About 85% of the drill's requests failing at the peak | Yes. 78 to 92% in each 10-second step from 19:26:30 until the connection came back |
| Pods stay ready; `ForecastApiDown` quiet | Yes. Both targets were up throughout |
| 5-minute burn rate past 14.4 within about 30 s of the 503s starting | It crossed between 19:26:30 (11.9) and 19:27:00 (27.9), about 2 minutes after the first 503. The first 503s were a trickle, and the window only crossed once the bulk came |
| 1-hour burn rate past 14.4 after 2 to 3 minutes of 503s | Yes. It crossed between 19:28:30 (13.0) and 19:29:00 (15.5). It was the window that held the page back |
| Page fires about 6 to 7 minutes after the cut, in Discord about 30 s later | A little later. It fired between 19:29:00 and 19:29:30, about 7 m 30 s after the cut, and Alertmanager sent it between 19:29:30 and 19:30:00 |
| The ticket probably fires too, and may come first | Yes. It fired at about 19:27:32 and reached the receiver at 19:28:02, 2 minutes before the page. Once the page fired, no further ticket message was sent |
| No latency alert | Yes. The 5-minute latency burn rate peaked at 0.8 |
| No 504s from the gateway | Yes. The slowest request took 1,864 ms, and there were no network errors |

In total, clients sent 7,501 requests:
- 1,037 failed (13.8%), all of them 503s from the service
- 1,011 were answered with stale data
- p95 was 17 ms

### Findings

**The alerts follow user impact, not the upstream.** For the first 3 minutes the upstream was completely down, but every request was answered, and no alert fired. That is what SLO alerts are meant to do. The cost is that the first warning came about 6 minutes after the upstream failed, when the cache had already run out. In production, the stale limit is 6 hours rather than 5 minutes. There, an upstream outage would be invisible to the alerts for hours, though plainly visible on the upstream dashboard.

A warning-level alert on the upstream itself would give notice before users are affected. An example is "breaker open for 10 minutes". It is not added here: an upstream outage that users don't feel is not a page, and the dashboard shows it. It is worth reconsidering if the stale limit stays at 6 hours.

**The 1-hour window decides how fast the page comes.** The 5-minute window was past 14.4 two minutes before the page fired. The hour before this drill held about 30 minutes of earlier drill traffic, so the 1-hour window needed about 2½ minutes of 503s to reach 7.2% failures. With traffic all hour, as production has, it would need about 5 minutes of an outage this size (7.2% of an hour ÷ 85% failing). That is the intended trade-off of the long window: a short blip does not page.

**The ticket arrived before the page.** It was predicted, and it comes from staging only getting traffic during tests: its 30-minute and 6-hour windows held little more than the drills. It is harmless, since the page followed 2 minutes later and the inhibit rule then held the ticket back. In production, with steady traffic, the 6-hour window would make the ticket the slower of the two.

**The stand-in receiver lost two messages; Alertmanager did not.** Alertmanager's counters show four messages sent to the Discord receiver during the drill, with no failures:
- the test alert's "Resolved" at about 19:20
- the ticket at 19:28:02
- the page between 19:29:30 and 19:30:00
- the page's "Resolved" between 19:34:30 and 19:35:00

The in-cluster stand-in (a `busybox nc` loop, used until the real Discord webhook is set) logged only the first two:
- `nc` answers as soon as it has sent its canned reply, and can close before it has read and printed the request.
- So Alertmanager saw a success, but the stand-in kept no record.

It was replaced after the drill with nginx, which reads each whole request before answering. A test alert then confirmed that both its "Firing" and "Resolved" messages are logged.
