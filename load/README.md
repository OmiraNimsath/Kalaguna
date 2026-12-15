# load

k6 load tests for `forecast-api`, always against staging, where it calls the recorded-response stub through Toxiproxy instead of Open-Meteo ([platform/drills](../platform/drills/README.md)). Test traffic stays off a free public API, and results are comparable between runs.

| Script | Load |
|---|---|
| `steady.js` | About 20 requests a second for 15 minutes |
| `spike.js` | 20/s for 2 minutes, up to 200/s over 30 s, held for 2 minutes, back to 20/s, then 2 minutes of recovery |

Both send the same mix from `common.js`: 60% current weather, 25% forecasts of 1 to 7 days, 10% the district list, and 5% an unknown district, whose 404 counts as a correct answer. Districts are picked at random.

The SLOs are the k6 thresholds, so a run that breaks them is marked failed:

- under 0.5% of requests fail
- 95% are answered within 500 ms

The scripts refuse to run against any host but staging's.

## Running

```bash
scripts/load-test.sh steady
scripts/load-test.sh spike
```

Extra arguments go to k6, for example `scripts/load-test.sh steady -e DURATION=2m` for a short trial. `RATE` changes the base rate.

Each run saves k6's summary to `results/<start time>-<image tag>-<test>.json` (UTC), together with the release and image tested and the start and end times, so a result can be matched to a version and to the Grafana dashboards for that period.

## Results

All against staging, image `v1-f9ab77a3` (release `forecast-api-5456f95d57`), two pods with 1 CPU and 512 MiB each.

| Run (UTC) | Test | Requests | Failed | p95 | Slowest | Thresholds |
|---|---|---|---|---|---|---|
| [2026-12-12 20:06](results/2026-12-12T2006Z-v1-f9ab77a3-steady.json) | steady | 16,942 at 16.2/s | 15.5% | 15.4 s | 2 min 30 s | failed |
| [2026-12-13 05:42](results/2026-12-13T0542Z-v1-f9ab77a3-steady.json) | steady | 18,001 at 20.0/s | 0 | 10 ms | 1.3 s | passed |
| [2026-12-13 05:57](results/2026-12-13T0557Z-v1-f9ab77a3-spike.json) | spike | 35,399, peaking at 200/s | 1 (0.003%) | 6 ms | 176 ms | passed |

**The first steady run failed because of the laptop, not the service.** Halfway through, the whole cluster stalled and restarted: Windows had run out of memory and was paging out WSL's memory (6,000 to 28,000 pages a second, with free RAM under 1 GB), so k3s's datastore queries took up to 21 s and liveness probes failed everywhere. Staging had no ready pod for about 5 minutes, and the gateway timed out. forecast-api itself answered every request that reached it without a 5xx. WSL's memory limit was lowered from 10 to 9 GB, and k3s's internal metrics, which nothing read, were dropped from Prometheus; both runs after that saw almost no paging. See "Cluster under stress" in [docs/runbook.md](../docs/runbook.md).

**At 200 requests a second the service had plenty of room.** From Prometheus during the spike:

- CPU peaked at 0.2 of each pod's 1 CPU, with 2.8% of scheduling periods throttled
- memory stayed near 255 MiB of 512 MiB
- the cache answered almost everything: the stub saw 469 upstream calls in 10 minutes, about one per district per pod each time the 60-second freshness ran out (each pod keeps its own cache)
- forecast-api returned no 5xx

The single failed request in the spike was not a 5xx from forecast-api (it counted none); k6 saw it fail between the client and the service.

### On AWS

One steady run on the AWS instance (`t3a.xlarge`), release `forecast-api-9d7fb9f4d`, image `v1-3ee3becb`, two pods.

| Run (UTC) | Test | Requests | Failed | p95 | Slowest | Thresholds |
|---|---|---|---|---|---|---|
| [2026-12-15 00:12](results/2026-12-15T0012Z-v1-3ee3becb-steady.json) | steady | 17,933 at 19.9/s | 134 (0.75%) | 8 ms | 15 s | **failed** |

**This run failed, and the cause is not known.** In its first minute one staging pod stopped answering its liveness probe, and Kubernetes killed and restarted it (exit code 137). k6 needed up to 116 concurrent users in the first 30 seconds, then fell back to normal, so requests were stuck waiting during that time. The slowest took 15 seconds. The killed container's log holds only its two startup lines. The service's own 5xx rate stayed at zero, because requests that never got an answer from a pod are not counted there.
