// Shared by every scenario: target, request + body check, SLO thresholds, load shapes, env parsing.
import http from 'k6/http';
import { check } from 'k6';
import exec from 'k6/execution';
import { Counter, Rate } from 'k6/metrics';

export const SLO = { p95Ms: 500, successRate: 0.99 };
export const BASE_URL = __ENV.BASE_URL || 'http://web-portal.prod.svc.cluster.local:8080/';
export const TEST_ID = __ENV.TEST_ID || 'local';
export const TIMEOUT_S = seconds(__ENV.TIMEOUT || '5s');
export const FAILURE_REASONS = ['network', 'http_status', 'upstream_error', 'unexpected_body'];

// Markers from apps/web-portal/app/page.js. React SSR puts <!-- --> between adjacent text nodes.
const HEADING = '<h1>Siparişler</h1>';
const ORDER_ROW = /<td>ORD-\d+<\/td>/; // no /g: test() would keep lastIndex between calls
const SUMMARY_LINE = /Toplam (?:<!-- -->)?<strong>\d+<\/strong>/;
const UPSTREAM_ERROR = /ulaşılamadı:\s*(?:<!-- -->)?([^<]*)/; // page.js error branch, still HTTP 200
const MAX_LOG_LINES_PER_VU = 20;

const visible = new Rate('order_list_visible');
const failed = {};
for (const reason of FAILURE_REASONS) failed[reason] = new Counter(`failed_${reason}`);
let logged = 0;

export function classify(res) {
  if (res.status === 0) return 'network';
  if (res.status !== 200) return 'http_status';
  const body = typeof res.body === 'string' ? res.body : '';
  if (UPSTREAM_ERROR.test(body)) return 'upstream_error';
  if (body.indexOf(HEADING) < 0 || !ORDER_ROW.test(body) || !SUMMARY_LINE.test(body)) return 'unexpected_body';
  return null;
}

export function visit(tags, logFailures) {
  const t = Object.assign({ name: 'portal_home' }, tags);
  const res = http.get(BASE_URL, { timeout: `${TIMEOUT_S}s`, tags: t });
  const reason = classify(res);
  visible.add(reason === null, t);
  check(res, { 'status 200': (r) => r.status === 200, 'order list visible': () => reason === null }, t);
  if (reason !== null) {
    failed[reason].add(1, t);
    if (logFailures && logged < MAX_LOG_LINES_PER_VU) {
      logged++;
      console.warn(describe(res, reason));
    }
  }
  return reason;
}

function describe(res, reason) {
  const body = typeof res.body === 'string' ? res.body : '';
  const m = reason === 'upstream_error' ? UPSTREAM_ERROR.exec(body) : null;
  const detail = m ? m[1].trim() : res.error || body.slice(0, 160).replace(/\s+/g, ' ');
  return `order list not visible: reason=${reason} status=${res.status} duration_ms=${Math.round(res.timings.duration)} detail="${detail}"`;
}

export function sloThresholds(opts) {
  const o = Object.assign({ open: true, zeroFailures: false, phases: [] }, opts);
  const t = {
    http_req_duration: [`p(95)<${SLO.p95Ms}`],
    order_list_visible: [`rate>=${SLO.successRate}`],
  };
  if (o.open) t.dropped_iterations = ['count==0'];
  if (o.zeroFailures) for (const reason of FAILURE_REASONS) t[`failed_${reason}`] = ['count==0'];
  for (const p of o.phases) {
    t[`http_req_duration{phase:${p}}`] = [`p(95)<${SLO.p95Ms}`];
    t[`order_list_visible{phase:${p}}`] = [`rate>=${SLO.successRate}`];
  }
  return t;
}

export function buildOptions(name, scenario, thresholds) {
  const scenarios = {};
  scenarios[name] = scenario;
  return {
    scenarios,
    thresholds,
    tags: { testid: TEST_ID },
    summaryTrendStats: ['avg', 'min', 'med', 'p(90)', 'p(95)', 'p(99)', 'max', 'count'],
  };
}

// k6 rates are integers per timeUnit; per-minute keeps decimal req/s (e.g. 2.5) exact enough.
export function perMinute(rps) {
  return rps > 0 ? Math.max(1, Math.round(rps * 60)) : 0;
}

// Enough VUs for every in-flight request even if all hit the timeout, so dropped_iterations
// can only mean the generator fell behind, not the system under test.
export function vusFor(peakRps) {
  return __ENV.VUS ? Math.ceil(positive('VUS')) : Math.ceil(peakRps * TIMEOUT_S * 1.1) + 2;
}

export function constantArrival(rps, durationS) {
  const vus = vusFor(rps);
  return {
    executor: 'constant-arrival-rate',
    rate: perMinute(rps),
    timeUnit: '1m',
    duration: `${durationS}s`,
    preAllocatedVUs: vus,
    maxVUs: vus,
  };
}

// segments: [{ label, sec, rps }]; each becomes one stage that moves linearly to rps.
export function rampingArrival(startRps, segments) {
  let peak = startRps;
  const stages = [];
  for (const s of segments) {
    peak = Math.max(peak, s.rps);
    stages.push({ target: perMinute(s.rps), duration: `${s.sec}s` });
  }
  const vus = vusFor(peak);
  return {
    executor: 'ramping-arrival-rate',
    startRate: perMinute(startRps),
    timeUnit: '1m',
    stages,
    preAllocatedVUs: vus,
    maxVUs: vus,
  };
}

// Phase from the iteration's place in k6's own schedule, never the wall clock: Docker Desktop's VM clock
// jumps when it resyncs, which moved whole seconds of requests into the next phase.
export function phaseAt(segments, startRps = 0) {
  const n = exec.scenario.iterationInTest + 1;
  let prev = perMinute(startRps) / 60;
  let scheduled = 0;
  for (const s of segments) {
    const rate = perMinute(s.rps) / 60;
    scheduled += ((prev + rate) / 2) * s.sec;
    prev = rate;
    if (n <= scheduled + 0.5) return s.label;
  }
  return segments[segments.length - 1].label;
}

export function phaseTotals(segments, labels) {
  return labels.map((label) => ({
    label,
    sec: segments.filter((s) => s.label === label).reduce((sum, s) => sum + s.sec, 0),
  }));
}

export function positive(name, def) {
  const raw = __ENV[name];
  if (raw === undefined || raw === '') return def;
  const v = Number(raw);
  if (!Number.isFinite(v) || v <= 0) throw new Error(`${name} must be a positive number, got "${raw}"`);
  return v;
}

export function list(name, def) {
  const raw = __ENV[name];
  if (raw === undefined || raw === '') return def;
  return raw.split(',').map((item) => {
    const v = Number(item.trim());
    if (!Number.isFinite(v) || v <= 0) throw new Error(`${name} must be a comma separated list of positive numbers, got "${raw}"`);
    return v;
  });
}

export function duration(name, def) {
  return seconds(__ENV[name] || def);
}

export function flag(name, def) {
  const raw = __ENV[name];
  if (raw === undefined || raw === '') return def;
  return /^(1|true|yes)$/i.test(raw);
}

export function seconds(text) {
  const units = { ms: 0.001, s: 1, m: 60, h: 3600 };
  const re = /(\d+(?:\.\d+)?)(ms|s|m|h)/g;
  let total = 0;
  let matched = '';
  let m;
  while ((m = re.exec(text)) !== null) {
    total += Number(m[1]) * units[m[2]];
    matched += m[0];
  }
  if (matched === '' || matched !== text) throw new Error(`invalid duration "${text}" (use e.g. 90s, 5m, 1m30s)`);
  return total;
}
