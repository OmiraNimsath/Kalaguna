// Steady load: about 20 requests a second for 15 minutes, spread across the
// districts and endpoints. Run with scripts/load-test.sh steady.
import { oneRequest, SLO_THRESHOLDS } from './common.js';

export const options = {
  scenarios: {
    steady: {
      executor: 'constant-arrival-rate',
      rate: Number(__ENV.RATE || 20),
      timeUnit: '1s',
      duration: __ENV.DURATION || '15m',
      preAllocatedVUs: 50,
      maxVUs: 200,
    },
  },
  thresholds: SLO_THRESHOLDS,
};

export default function () {
  oneRequest();
}
