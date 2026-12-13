// spike: base rate, sudden jump, hold, back to base. Does the SLO hold during the spike, and does it recover?
import { buildOptions, duration, flag, phaseAt, phaseTotals, positive, rampingArrival, sloThresholds, visit } from './lib.js';
import { summarize } from './summary.js';

const BASE_RATE = positive('BASE_RATE', 2);
const SPIKE_RATE = positive('SPIKE_RATE', 20);
const RAMP_S = duration('SPIKE_RAMP', '10s');
const LOG_FAILURES = flag('LOG_FAILURES', false);

const segments = [
  { label: 'base', sec: duration('BASE_DURATION', '1m'), rps: BASE_RATE },
  { label: 'ramp_up', sec: RAMP_S, rps: SPIKE_RATE },
  { label: 'spike', sec: duration('SPIKE_DURATION', '2m'), rps: SPIKE_RATE },
  { label: 'ramp_down', sec: RAMP_S, rps: BASE_RATE },
  { label: 'recovery', sec: duration('RECOVERY_DURATION', '3m'), rps: BASE_RATE },
];
const phases = ['base', 'spike', 'recovery'];
const scenario = rampingArrival(BASE_RATE, segments);

export const options = buildOptions('spike', scenario, sloThresholds({ phases }));

export default function () {
  visit({ phase: phaseAt(segments, BASE_RATE) }, LOG_FAILURES);
}

export function handleSummary(data) {
  return summarize(
    data,
    'spike',
    { baseRate: BASE_RATE, spikeRate: SPIKE_RATE, segments, vus: scenario.maxVUs },
    phaseTotals(segments, phases)
  );
}
