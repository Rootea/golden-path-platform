// stress: staircase of arrival rates. At which step does the SLO break?
// Each step is evaluated on its own (phase tag), so the summary shows the last green step.
import { buildOptions, duration, flag, list, phaseAt, phaseTotals, rampingArrival, sloThresholds, visit } from './lib.js';
import { summarize } from './summary.js';

const STEPS = list('STEPS', [2, 4, 6, 8, 10, 15, 20, 30]);
const RAMP_S = duration('RAMP', '10s');
const STEP_S = duration('STEP_DURATION', '1m');
const LOG_FAILURES = flag('LOG_FAILURES', false);

const segments = [];
for (const rps of STEPS) {
  segments.push({ label: 'ramp', sec: RAMP_S, rps });
  segments.push({ label: `${rps}rps`, sec: STEP_S, rps });
}
const phases = STEPS.map((rps) => `${rps}rps`);
const scenario = rampingArrival(0, segments);

export const options = buildOptions('stress', scenario, sloThresholds({ phases }));

export default function () {
  visit({ phase: phaseAt(segments) }, LOG_FAILURES);
}

export function handleSummary(data) {
  return summarize(
    data,
    'stress',
    { steps: STEPS, rampS: RAMP_S, stepS: STEP_S, vus: scenario.maxVUs },
    phaseTotals(segments, phases)
  );
}
