// smoke: one VU, sequential requests. Is prod up and does every page show the order list?
import { buildOptions, flag, positive, sloThresholds, TIMEOUT_S, visit } from './lib.js';
import { summarize } from './summary.js';

const ITERATIONS = Math.ceil(positive('ITERATIONS', 30));
const LOG_FAILURES = flag('LOG_FAILURES', true);

export const options = buildOptions(
  'smoke',
  {
    executor: 'per-vu-iterations',
    vus: 1,
    iterations: ITERATIONS,
    maxDuration: `${Math.ceil(ITERATIONS * TIMEOUT_S) + 30}s`,
  },
  sloThresholds({ open: false, zeroFailures: true })
);

export default function () {
  visit({}, LOG_FAILURES);
}

export function handleSummary(data) {
  return summarize(data, 'smoke', { iterations: ITERATIONS });
}
