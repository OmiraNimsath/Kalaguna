# 0012. Serve stale data at once while the upstream is failing, and never retry a timeout

- Date: 2026-12-14
- Status: accepted

## Context

The slow upstream drill ([docs/drills/slow-upstream.md](../drills/slow-upstream.md)) showed that the cache protected availability but not response times. With a 3-second upstream delay, 9.5% of requests waited about 7.4 s each. Two things combined:

- **A lookup with stale data still waited for the upstream before falling back to it.** The plan's retries ("up to 2, with backoff, only on timeouts and 5xx") made each wait 3 × 2 s, plus 1.4 s of retry waits. Ballerina's retry client also waits after its final attempt.
- **The circuit breaker let bursts of calls through.** Ballerina's breaker (http 2.17.5) times its reset from the last recorded failure. While one trial call waits for its timeout, nothing has been recorded yet, so about every other new lookup goes through as another trial. Every 30 seconds, about 8 to 10 requests per pod waited 7.4 s.

The breaker's behaviour is in the library and cannot be changed by configuration. Retrying a timeout seldom helps. A slow upstream is usually an overloaded one, and asking again adds to its load while the user waits longer.

## Decision

- **While the last upstream call has failed, a lookup that has servable stale data returns it at once** (marked `"stale": true`, as before) and starts a background refresh. Each district has at most one background refresh running at a time. When a refresh succeeds, lookups go back to calling the upstream directly.
- **Retries are done by the service, not the HTTP client, and only for failures another try may fix:** a 5xx response, or a connection that could not be made. A timeout is never retried, and an open circuit breaker is not either. The waits between attempts stay 0.2 s, then 0.4 s, and there is no wait after the last attempt.
- The circuit breaker stays, with the same settings. Its bursts now happen in background refreshes, so no request waits for them.

## Consequences

- Against a slow upstream, only the lookups that start before the first failure is known wait, for one 2-second timeout. After that, every request with cached data is answered from the cache at once.
- Against a dead upstream, a refused lookup takes about 0.6 s with its retries, instead of 1.4 s, and only until the first failure is known.
- `"stale": true` still means "the upstream is failing". Stale data is never served while the upstream is believed healthy.
- The circuit breaker now counts every attempt, not every lookup, because the retries happen outside it. A lookup that fails three times counts three failures, so the breaker opens sooner. That is the safer direction.
- A lookup with no usable cached data still calls the upstream and can wait up to 2 s. There is nothing better to give it.
- Recovery still depends on traffic: a district is refreshed when someone asks for it. That is enough for a cache whose whole purpose is the requests people make.
- It does not fix the case in finding 2 of the drill, where data expires while the breaker is still in its 30-second wait. A background refresh goes through the same breaker.
- This replaces the plan's "retries on timeouts and 5xx" with "retries on 5xx and failed connections only".
