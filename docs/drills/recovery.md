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

*To be filled in from the drill's results file.*
