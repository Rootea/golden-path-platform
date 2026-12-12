// load: constant arrival rate. Is the SLO met at RATE req/s for DURATION?
import { buildOptions, constantArrival, duration, flag, positive, sloThresholds, visit } from './lib.js';
import { summarize } from './summary.js';

const RATE = positive('RATE', 3);
const DURATION_S = duration('DURATION', '5m');
const LOG_FAILURES = flag('LOG_FAILURES', false);
const scenario = constantArrival(RATE, DURATION_S);

export const options = buildOptions('load', scenario, sloThresholds());

export default function () {
  visit({}, LOG_FAILURES);
}

export function handleSummary(data) {
  return summarize(data, 'load', { rate: RATE, durationS: DURATION_S, vus: scenario.maxVUs });
}
