# Drill: recovery

## Before the drill

*Written on 2026-12-14, before the drill was run.*

### What is done

This is the second half of the [outage drill](upstream-outage.md). After 8 minutes of outage, `scripts/toxiproxy.sh up` lets connections through again. Traffic keeps running for 12 minutes, and the alerts are followed until they resolve.

### Expected

**Service**
- Each pod's breaker is open, trying one call about every 30 seconds. Within about 30 seconds of `up`, a trial call succeeds and the breaker closes (*Circuit breaker state by pod* back to 0).
- Lookups then reach the upstream again. Each district is refreshed the next time it is asked for, so the 503s stop within about 30 to 45 seconds of `up`.
- Answers are fresh again (`"stale": false`).

**Page alert**
- The 5-minute burn rate drops below 14.4 once the 503s are under 7.2% of the last 5 minutes' requests. That is about 5 minutes after `up`, and the page alert resolves then.
- The 1-hour burn rate stays above 14.4 for much longer. This is why the alert needs both windows: the short one lets it clear soon after the problem ends.
- Alertmanager sends updates at most every 5 minutes. So the Discord "Resolved" message comes between about 5 and 10 minutes after `up`.

**Ticket alert**
- Its 30-minute window still holds the outage, so it keeps firing until the 503s have left that window, about 30 minutes after `up`.
- If its message was held back while the page fired, it may now reach Discord after the page's "Resolved". The rules work as written here: a ticket is meant to stay open longer than a page.
- Its "Resolved" message comes about 30 minutes after `up`. That is after the drill script stops, so it is checked afterwards from Prometheus' alert history.

## After the drill

The second half of the outage drill, run on 2026-12-13 against release `forecast-api-5456f95d57`. Full timeline: [results/2026-12-13T1916Z-outage.md](results/2026-12-13T1916Z-outage.md). The connection came back at 19:29:44:
- the 503s had stopped 23 seconds later
- the page alert resolved about 5 minutes after the connection came back, between 19:34:30 and 19:35:00
- the ticket alert resolved about 30 minutes after the connection came back, between 19:59:30 and 20:00:00

| Expected | What happened |
|---|---|
| A trial call succeeds and the breakers close within about 30 s | Yes. Both breakers showed closed at the next 30-second step (19:30:30), and that minute's upstream calls were mostly successes |
| 503s stop within about 30 to 45 s | Faster. The last 503 was at 19:30:07, 23 s after `up` |
| Answers are fresh again | Yes. No stale answers after recovery: every entry had already expired, so each lookup fetched fresh data. The refreshes all came at once, so the next minute's slowest request took 189 ms. After that, response times were back to normal |
| Page resolves about 5 minutes after `up` | Yes. The 5-minute burn rate fell from 147.8 at 19:30:30 to 8.3 at 19:34:30 and 0 at 19:35:00, and the alert resolved between 19:34:30 and 19:35:00 |
| The 1-hour burn rate stays above 14.4 much longer | Yes. It was still 15.8 when the record ended at 19:42:30, 13 minutes after recovery. The page cleared because of its 5-minute window, as designed |
| "Resolved" in Discord 5 to 10 minutes after `up` | At the early end. Alertmanager sent it between 19:34:30 and 19:35:00, because its 5-minute update cycle happened to line up with the resolution. As described in [the outage drill](upstream-outage.md#findings), the stand-in receiver used for this drill did not log it, but Alertmanager counted it as delivered |
| Ticket keeps firing until about 30 minutes after `up` | Yes. Checked afterwards from Prometheus: it resolved between 19:59:30 and 20:00:00, when the last 503 (19:30:07) left its 30-minute window. Its "Resolved" message reached the receiver at 20:03:02, on Alertmanager's next 5-minute cycle. After the drill traffic stopped at 19:41, its 30-minute burn rate even *rose*, from 34.5 to 42.8 by 19:55: the good requests from before the outage were leaving the window while the 503s were still inside it |
| The ticket may reach Discord after the page's "Resolved", if it was held back | It had not been held back: it was sent 2 minutes before the page. Alertmanager does not repeat a message for an alert it has already notified until its 4-hour repeat interval, so no second ticket message came |

### What this shows

Recovery needed nothing from anyone. Once the upstream was back:
- the breakers closed on their own
- the first lookups refreshed the cache
- users were served normally within 23 seconds

The two alerts cleared on their own schedules. The page cleared about 5 minutes after the problem ended, and the ticket held on for about half an hour. That matches the design: a page means "act now" and should stop soon after the problem stops, while a ticket records that a real part of the error budget was spent.
