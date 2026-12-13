// Spike: steady load, then a jump to 10 times as much for 2 minutes, then
// back. Shows how response times and CPU change, and whether the pods keep
// up. Run with scripts/load-test.sh spike.
import { oneRequest, SLO_THRESHOLDS } from './common.js';

const BASE = Number(__ENV.RATE || 20);

export const options = {
  scenarios: {
    spike: {
      executor: 'ramping-arrival-rate',
      startRate: BASE,
      timeUnit: '1s',
      preAllocatedVUs: 50,
      maxVUs: 400,
      stages: [
        { duration: '2m', target: BASE },       // steady
        { duration: '30s', target: BASE * 10 }, // ramp up
        { duration: '2m', target: BASE * 10 },  // hold the spike
        { duration: '30s', target: BASE },      // ramp down
        { duration: '2m', target: BASE },       // recovery
      ],
    },
  },
  thresholds: SLO_THRESHOLDS,
};

export default function () {
  oneRequest();
}
