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

*To be filled in from the drill's results file.*
