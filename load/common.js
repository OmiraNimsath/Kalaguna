// What every load test sends: a mix of forecast-api's endpoints across the
// 25 districts, through OpenRiti's gateway, to staging only.
import http from 'k6/http';
import { check } from 'k6';

// Staging is the only environment load tests may touch: its upstream is the
// recorded-response stub, so no traffic reaches Open-Meteo. scripts/load-test.sh
// sets these; the defaults are for running k6 by hand on the same machine.
export const BASE_URL = __ENV.BASE_URL || 'http://localhost:19080/forecast-api-api';
export const HOST = __ENV.HOST || 'staging-default.openchoreoapis.localhost';

if (!HOST.startsWith('staging-')) {
  throw new Error(`load tests run against staging only, not ${HOST}`);
}

// The slugs from forecast-api/district_data.bal.
const DISTRICTS = [
  'ampara', 'anuradhapura', 'badulla', 'batticaloa', 'colombo', 'galle', 'gampaha',
  'hambantota', 'jaffna', 'kalutara', 'kandy', 'kegalle', 'kilinochchi', 'kurunegala',
  'mannar', 'matale', 'matara', 'monaragala', 'mullaitivu', 'nuwara-eliya',
  'polonnaruwa', 'puttalam', 'ratnapura', 'trincomalee', 'vavuniya',
];

const params = (route, extra = {}) => ({ headers: { Host: HOST }, tags: { route }, ...extra });

// A 404 for an unknown district is a correct answer, not a failure.
const notFoundIsExpected = http.expectedStatuses(404);

function pick(list) {
  return list[Math.floor(Math.random() * list.length)];
}

// One request from the mix: mostly current weather, then forecasts, the
// district list, and a few mistyped districts. Returns the route and the
// response, for scripts that look at more than the status.
export function oneRequest() {
  const roll = Math.random();
  if (roll < 0.6) {
    const res = http.get(`${BASE_URL}/weather/${pick(DISTRICTS)}`, params('weather'));
    check(res, { 'weather: 200': (r) => r.status === 200 });
    return { route: 'weather', res };
  }
  if (roll < 0.85) {
    const days = 1 + Math.floor(Math.random() * 7);
    const res = http.get(`${BASE_URL}/forecast/${pick(DISTRICTS)}?days=${days}`, params('forecast'));
    check(res, { 'forecast: 200': (r) => r.status === 200 });
    return { route: 'forecast', res };
  }
  if (roll < 0.95) {
    const res = http.get(`${BASE_URL}/districts`, params('districts'));
    check(res, { 'districts: 200': (r) => r.status === 200 });
    return { route: 'districts', res };
  }
  const res = http.get(`${BASE_URL}/weather/atlantis`,
    params('unknown', { responseCallback: notFoundIsExpected }));
  check(res, { 'unknown district: 404': (r) => r.status === 404 });
  return { route: 'unknown', res };
}

// The SLOs, as k6 thresholds: under 0.5% of requests may fail, and 95% must
// be answered within 500 ms. A run that breaks either is marked failed.
export const SLO_THRESHOLDS = {
  http_req_failed: ['rate<0.005'],
  http_req_duration: ['p(95)<500'],
  checks: ['rate>0.995'],
};
