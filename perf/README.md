# Load tests (k6)

k6 scenarios against the prod `web-portal` home page (`/`), run inside the cluster as a Job in the `loadtest` namespace.

| Path | Content |
|---|---|
| `scripts/lib.js` | target URL, request + body check, SLO thresholds, load shapes, env parsing |
| `scripts/summary.js` | `handleSummary`: readable stdout block plus one JSON document |
| `scripts/{smoke,load,stress,spike,rollout}.js` | scenarios |
| `k8s/job.yaml` | Job template, rendered by `run.sh` |
| `run.sh` | runner: ConfigMaps + Job, streams logs, saves results, exit code = verdict |
| `results/` | one `<UTC timestamp>-<scenario>.json` (summary) and `.log` (full log) per run |

## Prerequisites

- The kind cluster from `scripts/up.sh`. `run.sh` uses `$KUBECONFIG`, default `~/.kube/kind-case`, and refuses any context that does not start with `kind-` (`KUBE_CONTEXT=kind-...` picks another kind context).
- Namespace `loadtest` exists (created by GitOps) and the prod NetworkPolicy lets `loadtest` reach `web-portal:8080`. Without that rule every request ends as a `network` failure (timeout).
- `PROM_RW=1` only: the Prometheus remote-write receiver is enabled in the monitoring stack.
- One run at a time: `run.sh` refuses to start while another k6 pod is active.

## Run

```bash
bash perf/run.sh smoke
bash perf/run.sh load RATE=32 DURATION=5m             # measured capacity of the final config
bash perf/run.sh stress STEPS=16,20,24,28,32,36 STEP_DURATION=1m
bash perf/run.sh spike BASE_RATE=6 SPIKE_RATE=30 BASE_DURATION=2m SPIKE_DURATION=3m RECOVERY_DURATION=2m
bash perf/run.sh rollout CAPACITY=32 DURATION=8m
bash perf/run.sh load RATE=4 PROM_RW=1        # or: PROM_RW=1 bash perf/run.sh load RATE=4
```

`KEY=VALUE` pairs become environment variables of the k6 container (scripts read them through `__ENV`). Rates are requests per second and may be decimals. Do not pass `K6_VUS`, `K6_DURATION` or `K6_ITERATIONS`: k6 applies env options over the script and they would replace the scenario.

| Scenario | Executor | Question it answers | Parameters (default) |
|---|---|---|---|
| `smoke` | `per-vu-iterations`, 1 VU | Is prod up and does every page show the order list? Zero failures allowed. | `ITERATIONS` (30) |
| `load` | `constant-arrival-rate` | Is the SLO met at `RATE` req/s for `DURATION`? | `RATE` (3), `DURATION` (5m) |
| `stress` | `ramping-arrival-rate`, staircase | At which step does the SLO break? Every step is judged on its own. | `STEPS` (2,4,6,8,10,15,20,30), `STEP_DURATION` (1m), `RAMP` (10s) |
| `spike` | `ramping-arrival-rate` | Does the SLO hold during a sudden jump (HPA reaction time), and does it recover? | `BASE_RATE` (2), `SPIKE_RATE` (20), `BASE_DURATION` (1m), `SPIKE_RAMP` (10s), `SPIKE_DURATION` (2m), `RECOVERY_DURATION` (3m) |
| `rollout` | `constant-arrival-rate` | How many requests fail while a GitOps rollout runs at ~60% of capacity? Zero failures allowed. | `CAPACITY` (runs at 60% of it) or `RATE`, one is required; `DURATION` (10m) |

Every scenario also takes `BASE_URL` (`http://web-portal.prod.svc.cluster.local:8080/`), `TIMEOUT` (5s), `VUS` (computed, see below) and `LOG_FAILURES` (on for smoke and rollout, at most 20 lines per VU). `run.sh` sets `TEST_ID=<timestamp>-<scenario>`. The default rates are starting points, not capacity claims. Right after a rollout the JVM is cold (JIT warm-up), which can push smoke's p95 over 500 ms; rerun it to tell a cold start from a steady-state problem.

### Zero-downtime rollout run (3d)

1. Measure capacity first (procedure below).
2. `bash perf/run.sh rollout CAPACITY=<req/s> DURATION=10m`.
3. After about 2 minutes of steady load, push the commit that rolls both apps (for example a changed env value) and let Argo CD sync; watch `kubectl -n prod get pods -w`.
4. Keep at least 2 minutes of load after the rollout has finished.
5. The summary line `failed N: network ..., http_status ..., upstream_error ..., unexpected_body ...` is the answer. Each failure is also logged with its time and detail (`order list not visible: reason=... detail="..."`) in `results/<run>.log`, to line up with pod events.

## What counts as success

`page.js` renders upstream errors (orders-api down, its 3 s fetch timeout) as an HTTP 200 page, so the status code proves nothing. A request is a success (`order_list_visible`) only if the body contains all three markers of the success branch of `page.js`:

- `<h1>Siparişler</h1>`,
- at least one order row `<td>ORD-...</td>`,
- the summary line `Toplam <strong>N</strong>` (data from `/api/orders/summary`, the CPU-heavy call).

React SSR inserts `<!-- -->` between adjacent text nodes (`Ciro<!-- --> <strong>`); none of the markers spans two text nodes, and the summary regex tolerates a separator anyway. Failures are counted by reason: `network` (no response: timeout, reset, refused; status 0), `http_status` (not 200), `upstream_error` (the 200 error page `orders-api'ye ulaşılamadı: ...`; React escapes the apostrophe, so the match is on `ulaşılamadı:`), `unexpected_body` (200 without the markers). The two checks `status 200` and `order list visible` side by side show the gap between "HTTP OK" and "user sees orders".

The markers are derived from the JSX, not from a captured page: the first smoke run confirms them (it logs the reason and a body excerpt for each failure).

## SLO as thresholds

| Threshold | Scenarios | Why |
|---|---|---|
| `http_req_duration: p(95)<500` | all | SLO latency over all requests; timed-out and failed requests are included (k6 records them with status 0) |
| `order_list_visible: rate>=0.99` | all | SLO success rate |
| `dropped_iterations: count==0` | open-model ones | k6 could not start an iteration on time, so the offered load was lower than requested and the run is invalid |
| `failed_<reason>: count==0` | smoke, rollout | zero failed requests is the target |
| `<metric>{phase:<step>}` | stress, spike | the same SLO for every step / phase, shown as a table in the summary |

Request timeout is 5 s (`TIMEOUT`): above the portal's own 3 s upstream timeout, so a slow error page is still classified, but bounded. VUs are `ceil(peak rate x TIMEOUT x 1.1) + 2`, all pre-allocated: even if every request hits the timeout there is a free VU, so `dropped_iterations > 0` means the generator fell behind (CPU), never the system under test.

`abortOnFail` is not used: stress and spike must run their full profile to show where and how the system breaks, and rollout must count every failure until the end.

Exit codes (`run.sh` returns the k6 container's code): 0 all green, 99 thresholds crossed, 107 script error (for example rollout without `CAPACITY`/`RATE`), 137 generator OOMKilled.

## Load model

Load, stress, spike and rollout use arrival-rate executors (open model): a new request starts on schedule whether or not earlier ones have finished, the way independent users arrive. A closed model (N VUs in a loop) waits for each response before sending the next, so when the system slows down the offered load drops with it and the slow period produces fewer samples than it should (coordinated omission): latency looks better than what users get, and "RPS" becomes a result instead of a controlled input. Smoke stays closed (1 VU, sequential) because it checks correctness, not throughput.

## Why the generator runs in the cluster

Inside the cluster the load takes the same path as service traffic (Service DNS, kube-proxy, NetworkPolicy) and skips the host-to-kind hop (port-forward or ingress through Docker networking), which would add its own latency and become the bottleneck before the app does.

## Generator limits

- Job pod: 1 CPU / 1Gi with requests = limits (Guaranteed QoS), so its share is fixed and known. Pod security is the platform policy: UID 1000750000, GID 0, `runAsNonRoot`, read-only root filesystem, no privilege escalation, drop ALL, seccomp `RuntimeDefault`.
- No writable volume: with these scripts `k6 run` writes no files. k6 writes its config file only on `k6 cloud login` and downloads custom builds only through auto extension resolution, which the Job turns off (`K6_AUTO_EXTENSION_RESOLUTION=false`); the summary goes to stdout.
- kind nodes share the laptop's CPUs with the apps. Watch `kubectl top pod -n loadtest` during a run: close to 1 CPU means the generator, not the app, is the limit (`dropped_iterations` confirms it).
- `activeDeadlineSeconds: 7200` stops any run after 2 hours; finished Jobs stay for 24 h (`ttlSecondsAfterFinished`) for their logs. Ctrl-C in `run.sh` deletes the Job and stops the load.
- Leftovers after a crash: `kubectl -n loadtest delete job,configmap -l app.kubernetes.io/name=k6`.

## Reading the results

- stdout (streamed by `run.sh`): totals, latency percentiles, success rate, failures by reason, checks, the per-step / per-phase table (stress, spike) and every threshold with `ok` / `FAIL`, ending in `RESULT: PASS` or `RESULT: FAIL`.
- `results/<ts>-<scenario>.json`: `passed`, `params`, `requests`, `rps`, `droppedIterations`, `latencyMs`, `orderListVisible`, `failures`, `checks`, `breakdown`, `thresholds`, and `k6` (raw k6 summary data). These are the numbers for `docs/PERFORMANCE.md`, next to the commit that was measured.
- `results/<ts>-<scenario>.log`: the full container log, including the timestamped failure lines.
- Prometheus (`PROM_RW=1`, output `experimental-prometheus-rw`): `k6_http_req_duration_p95`, `k6_http_req_duration_p99` (seconds), `k6_order_list_visible_rate`, `k6_http_reqs_total`, `k6_dropped_iterations_total`, `k6_vus`, with labels such as `testid`, `scenario`, `phase`, `status`. Trap: k6 never resets these trend stats, so they are cumulative per series since it first appeared; use them to see when something changed (next to pod CPU, throttling and HPA replicas), and the summary for the verdict.

## Finding the max sustainable RPS

1. `smoke` is green on the commit being measured.
2. `stress` with the default steps: the last green step is the rough knee `S`.
3. `load` with `DURATION=5m` at rates around `S`, from about 30% below it upwards in ~10% steps. Between runs wait until CPU is idle and the HPA (if any) is back to its minimum.
4. The highest rate with every threshold green (p95, order list visible, no dropped iterations) is the candidate `R`.
5. Run `load` at `R` three more times: three greens make `R` the capacity; otherwise step down and repeat.
6. Record every run, red ones included, in `docs/PERFORMANCE.md` with the commit and the JSON numbers.

## k6 version

`grafana/k6:2.4.0@sha256:d41bb79cd8de5a7ad619b53570e3712633e8bff0937010a5c6c57a4747e7a276` (multi-arch index, resolved from the Docker Hub registry API). The image runs `k6` as UID 12345 from `/home/k6`; the pod overrides the UID. v2 points that shaped these scripts:

- `handleSummary` still receives the classic data shape in v2.4.0 (the new machine-readable format stays behind `--new-machine-readable-summary`); `summary.js` reads the classic shape.
- The built-in text summary is not importable, and the docs point to a remote jslib import; `summary.js` prints its own block instead, so nothing is downloaded at runtime.
- `experimental-prometheus-rw` is deprecated since v2.4.0: it works and logs a warning, removal is planned for v3 (replacement: the `opentelemetry` output).
- Removed in v2 but not used here: `externally-controlled` executor, `--no-summary`, `--summary-mode=legacy`, `k6 login`; the REST API no longer starts by default.
- Unchanged: arrival-rate executors, threshold syntax (including `abortOnFail`), exit code 99 for crossed thresholds.
