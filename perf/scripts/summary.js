// perf/run.sh extracts the JSON between the markers; reads the default data shape, so no --new-machine-readable-summary.
import { BASE_URL, FAILURE_REASONS, SLO, TEST_ID, TIMEOUT_S } from './lib.js';

export const JSON_BEGIN = 'K6_SUMMARY_JSON_BEGIN';
export const JSON_END = 'K6_SUMMARY_JSON_END';

export function summarize(data, scenario, params, phases) {
  const metrics = data.metrics;
  const values = (name) => (metrics[name] && metrics[name].values) || {};
  const reqs = values('http_reqs');
  const dur = metrics['http_req_duration{name:portal_home}'] ? values('http_req_duration{name:portal_home}') : values('http_req_duration'); // smoke excludes its warm-up
  const vis = values('order_list_visible');

  const failures = {};
  for (const reason of FAILURE_REASONS) failures[reason] = values(`failed_${reason}`).count || 0;

  const thresholds = [];
  for (const name of Object.keys(metrics).sort()) {
    const t = metrics[name].thresholds || {};
    for (const expr of Object.keys(t)) thresholds.push({ metric: name, threshold: expr, ok: t[expr].ok });
  }

  const breakdown = (phases || []).map((p) => {
    const tag = `{phase:${p.label}}`;
    const d = values(`http_req_duration${tag}`);
    const v = values(`order_list_visible${tag}`);
    const n = (v.passes || 0) + (v.fails || 0);
    return {
      phase: p.label,
      seconds: p.sec,
      requests: n,
      rps: p.sec > 0 ? n / p.sec : 0,
      p95Ms: d['p(95)'],
      orderListVisible: v.rate,
      failed: v.fails || 0,
      ok: thresholds.filter((t) => t.metric.indexOf(tag) > 0).every((t) => t.ok),
    };
  });

  const report = {
    scenario,
    testid: TEST_ID,
    target: BASE_URL,
    finishedAt: new Date().toISOString(),
    passed: thresholds.every((t) => t.ok),
    slo: { p95Ms: SLO.p95Ms, orderListVisible: SLO.successRate },
    params: Object.assign({ timeoutS: TIMEOUT_S }, params),
    durationS: data.state.testRunDurationMs / 1000,
    requests: reqs.count || 0,
    rps: reqs.rate || 0,
    droppedIterations: values('dropped_iterations').count || 0,
    latencyMs: { avg: dur.avg, med: dur.med, p90: dur['p(90)'], p95: dur['p(95)'], p99: dur['p(99)'], max: dur.max },
    orderListVisible: { rate: vis.rate, passes: vis.passes || 0, fails: vis.fails || 0 },
    failures,
    checks: (data.root_group.checks || []).map((c) => ({ name: c.name, passes: c.passes, fails: c.fails })),
    breakdown,
    thresholds,
    k6: { metrics: data.metrics, root_group: data.root_group },
  };

  return { stdout: `\n${render(report)}\n${JSON_BEGIN}\n${JSON.stringify(report, null, 2)}\n${JSON_END}\n` };
}

function render(r) {
  const v = r.orderListVisible;
  const l = r.latencyMs;
  const lines = [
    `== k6 ${r.scenario}  testid=${r.testid}`,
    `target    ${r.target}`,
    `run       ${Math.round(r.durationS)}s, ${r.requests} requests (${r.rps.toFixed(2)}/s), dropped iterations ${r.droppedIterations}`,
    `latency   avg ${ms(l.avg)}  med ${ms(l.med)}  p90 ${ms(l.p90)}  p95 ${ms(l.p95)}  p99 ${ms(l.p99)}  max ${ms(l.max)}`,
    `success   order list visible ${pct(v.rate)} (${v.passes} of ${v.passes + v.fails})`,
    `failed    ${v.fails}: ${FAILURE_REASONS.map((k) => `${k} ${r.failures[k]}`).join(', ')}`,
    `checks    ${r.checks.map((c) => `${c.name} ${c.passes}/${c.passes + c.fails}`).join(', ')}`,
  ];
  if (r.breakdown.length > 0) {
    lines.push('', col('phase', 12) + col('requests', 10) + col('req/s', 8) + col('p95', 10) + col('visible', 10) + 'SLO');
    for (const b of r.breakdown) {
      lines.push(col(b.phase, 12) + col(b.requests, 10) + col(b.rps.toFixed(2), 8) + col(ms(b.p95Ms), 10) + col(pct(b.orderListVisible), 10) + (b.ok ? 'ok' : 'FAIL'));
    }
  }
  lines.push('', 'thresholds');
  for (const t of r.thresholds) lines.push(`  ${t.ok ? 'ok  ' : 'FAIL'}  ${col(t.metric, 44)}${t.threshold}`);
  const crossed = r.thresholds.filter((t) => !t.ok).length;
  lines.push('', r.passed ? 'RESULT: PASS (all thresholds green)' : `RESULT: FAIL (${crossed} of ${r.thresholds.length} thresholds crossed)`);
  return lines.join('\n');
}

function col(value, width) {
  return String(value).padEnd(width);
}

function ms(value) {
  if (value === undefined || value === null) return '-';
  return value >= 1000 ? `${(value / 1000).toFixed(2)}s` : `${Math.round(value)}ms`;
}

function pct(rate) {
  return rate === undefined || rate === null ? '-' : `${(rate * 100).toFixed(2)}%`;
}
