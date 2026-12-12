// rollout: constant load at ~60% of capacity while a GitOps rollout runs. How many requests failed?
// Zero-failure thresholds: a single failed request turns the run red.
import { buildOptions, constantArrival, duration, flag, positive, sloThresholds, visit } from './lib.js';
import { summarize } from './summary.js';

const CAPACITY = positive('CAPACITY');
const RATE = positive('RATE') || (CAPACITY ? Math.round(CAPACITY * 0.6 * 100) / 100 : undefined);
if (!RATE) throw new Error('rollout needs CAPACITY=<max sustainable req/s> (runs at 60%) or RATE=<req/s>');
const DURATION_S = duration('DURATION', '10m');
const LOG_FAILURES = flag('LOG_FAILURES', true);
const scenario = constantArrival(RATE, DURATION_S);

export const options = buildOptions('rollout', scenario, sloThresholds({ zeroFailures: true }));

export default function () {
  visit({}, LOG_FAILURES);
}

export function handleSummary(data) {
  return summarize(data, 'rollout', { capacity: CAPACITY, rate: RATE, durationS: DURATION_S, vus: scenario.maxVUs });
}
