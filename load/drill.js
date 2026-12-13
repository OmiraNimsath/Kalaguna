// Background traffic for the failure drills (docs/drills/): a light, steady
// load with the same mix as the load tests, so the SLIs, dashboards and
// alerts have something to react to while the upstream is slowed down or
// cut off. scripts/drill.sh runs it and reads its per-request output.
//
// Unlike steady.js and spike.js it has no SLO thresholds: failures are the
// point of a drill, so the run is never marked failed for them.
import { Counter } from 'k6/metrics';
import { oneRequest } from './common.js';

// Answers served from old cached data because the upstream failed. The
// service marks them with the X-Data-Stale header.
const staleAnswers = new Counter('stale_answers');

export const options = {
  scenarios: {
    drill: {
      executor: 'constant-arrival-rate',
      rate: Number(__ENV.RATE || 5),
      timeUnit: '1s',
      duration: __ENV.DURATION || '10m',
      preAllocatedVUs: 20,
      // A lookup that keeps timing out takes about 7.4 s, so slow answers
      // need spare VUs to keep the arrival rate steady.
      maxVUs: 100,
    },
  },
};

export default function () {
  const { route, res } = oneRequest();
  if (res.headers['X-Data-Stale'] === 'true') {
    staleAnswers.add(1, { route });
  }
}
