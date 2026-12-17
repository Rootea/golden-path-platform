// smoke: one VU, sequential requests. Is prod up and does every page show the order list?
import http from 'k6/http';
import { BASE_URL, buildOptions, flag, positive, sloThresholds, TIMEOUT_S, visit } from './lib.js';
import { summarize } from './summary.js';

const ITERATIONS = Math.ceil(positive('ITERATIONS', 30));
const WARMUP = Math.max(0, Math.floor(Number(__ENV.WARMUP || 20)) || 0);
const LOG_FAILURES = flag('LOG_FAILURES', true);

// Warm-up requests are tagged name=warmup, so the latency SLO is judged on the measured portal_home requests only.
const thresholds = sloThresholds({ open: false, zeroFailures: true });
thresholds['http_req_duration{name:portal_home}'] = thresholds.http_req_duration;
delete thresholds.http_req_duration;

export const options = Object.assign(
  buildOptions(
    'smoke',
    {
      executor: 'per-vu-iterations',
      vus: 1,
      iterations: ITERATIONS,
      maxDuration: `${Math.ceil(ITERATIONS * TIMEOUT_S) + 30}s`,
    },
    thresholds
  ),
  { setupTimeout: `${Math.ceil(WARMUP * TIMEOUT_S) + 30}s` }
);

// A fresh JVM answers its first requests in ~1 s (docs/PERFORMANCE.md, 3d); results discarded, like the capacity warm-up.
export function setup() {
  for (let i = 0; i < WARMUP; i++) http.get(BASE_URL, { timeout: `${TIMEOUT_S}s`, tags: { name: 'warmup' } });
}

export default function () {
  visit({}, LOG_FAILURES);
}

export function handleSummary(data) {
  return summarize(data, 'smoke', { iterations: ITERATIONS, warmup: WARMUP });
}
