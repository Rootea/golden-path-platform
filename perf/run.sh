#!/usr/bin/env bash
# Run one k6 scenario as a Job in the loadtest namespace of the kind cluster (see perf/README.md).
# Usage: perf/run.sh <smoke|load|stress|spike|rollout> [KEY=VALUE ...]
set -euo pipefail

perf_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
namespace=loadtest
prom_rw_url=http://monitoring-kube-prometheus-prometheus.monitoring.svc:9090/api/v1/write

die() {
  printf 'run.sh: %s\n' "$*" >&2
  exit 1
}

usage() {
  printf 'usage: %s <smoke|load|stress|spike|rollout> [KEY=VALUE ...]\n' "$0" >&2
  exit 2
}

# Git Bash: kubectl.exe only understands Windows paths; native() converts ours, MSYS must not touch the rest.
export MSYS_NO_PATHCONV=1
native() {
  if [[ "$1" == /* ]] && command -v cygpath >/dev/null 2>&1; then
    cygpath -mp "$1"
  else
    printf '%s\n' "$1"
  fi
}

[[ $# -ge 1 ]] || usage
scenario="$1"
shift
case "$scenario" in
  smoke | load | stress | spike | rollout) ;;
  *) usage ;;
esac
command -v kubectl >/dev/null 2>&1 || die "kubectl not found in PATH"

if [[ -z "${KUBECONFIG:-}" ]]; then
  KUBECONFIG="$HOME/.kube/kind-case"
  [[ -f "$KUBECONFIG" ]] || die "$KUBECONFIG not found; create the cluster first (scripts/up.sh)"
fi
KUBECONFIG="$(native "$KUBECONFIG")"
export KUBECONFIG

ctx="${KUBE_CONTEXT:-$(kubectl config current-context 2>/dev/null || true)}"
[[ "$ctx" == kind-* ]] || die "refusing kube context '${ctx:-none}': only kind-* contexts are allowed (KUBECONFIG=$KUBECONFIG)"
k() { kubectl --context "$ctx" -n "$namespace" "$@"; }

kubectl --context "$ctx" get namespace "$namespace" >/dev/null 2>&1 ||
  die "namespace $namespace not found in $ctx (it is created by GitOps)"
active="$(k get pods -l app.kubernetes.io/name=k6 --field-selector=status.phase!=Succeeded,status.phase!=Failed -o name)"
[[ -z "$active" ]] || die "another k6 run is still active, run one at a time: $active"

stamp="$(date -u +%Y%m%dT%H%M%SZ)"
name="k6-$scenario-$(printf '%s' "$stamp" | tr '[:upper:]' '[:lower:]')"

keys=" "
env_args=()
prom_rw="${PROM_RW:-0}"
for kv in "$@"; do
  [[ "$kv" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]] || die "expected KEY=VALUE, got '$kv'"
  key="${kv%%=*}"
  case "$keys" in *" $key "*) die "duplicate key $key" ;; esac
  keys="$keys$key "
  if [[ "$key" == PROM_RW ]]; then prom_rw="${kv#*=}"; fi
  env_args+=("--from-literal=$kv")
done
default_env() {
  case "$keys" in
    *" ${1%%=*} "*) ;;
    *) env_args+=("--from-literal=$1") ;;
  esac
}
default_env "TEST_ID=$stamp-$scenario"
if [[ "$prom_rw" == 1 || "$prom_rw" == true ]]; then
  default_env K6_OUT=experimental-prometheus-rw
  default_env "K6_PROMETHEUS_RW_SERVER_URL=$prom_rw_url"
  default_env "K6_PROMETHEUS_RW_TREND_STATS=p(95),p(99)"
  default_env K6_PROMETHEUS_RW_STALE_MARKERS=true
fi

created=0
finished=0
cleanup() {
  if [[ $created == 1 && $finished == 0 ]]; then
    k delete job "$name" --ignore-not-found --wait=false >/dev/null 2>&1 || true
    printf 'run.sh: job %s deleted\n' "$name" >&2
  fi
  k delete configmap "$name-scripts" "$name-env" --ignore-not-found >/dev/null 2>&1 || true
}
trap cleanup EXIT
trap 'exit 130' INT TERM

k create configmap "$name-scripts" --from-file="$(native "$perf_dir/scripts")" >/dev/null
k create configmap "$name-env" "${env_args[@]}" >/dev/null
k label configmap "$name-scripts" "$name-env" app.kubernetes.io/name=k6 "app.kubernetes.io/instance=$name" >/dev/null
created=1
sed -e "s/__NAME__/$name/g" -e "s/__SCENARIO__/$scenario/g" "$perf_dir/k8s/job.yaml" | k create -f - >/dev/null
printf 'job %s/%s on %s, args: %s\n' "$namespace" "$name" "$ctx" "${*:-defaults}"

pod=""
phase=""
for ((i = 0; i < 150; i++)); do
  pod="$(k get pods -l "job-name=$name" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"
  if [[ -n "$pod" ]]; then
    phase="$(k get pod "$pod" -o jsonpath='{.status.phase}' 2>/dev/null || true)"
    if [[ -n "$phase" && "$phase" != Pending ]]; then break; fi
    waiting="$(k get pod "$pod" -o jsonpath='{.status.containerStatuses[0].state.waiting.reason}' 2>/dev/null || true)"
    case "$waiting" in
      ErrImagePull | ImagePullBackOff | InvalidImageName | CreateContainerConfigError | CreateContainerError)
        die "pod $pod cannot start: $waiting (kubectl -n $namespace describe pod $pod)"
        ;;
    esac
  fi
  sleep 2
done
[[ -n "$pod" && -n "$phase" && "$phase" != Pending ]] ||
  die "job $name has no started pod after 5 minutes (kubectl -n $namespace describe job $name)"

printf 'streaming %s (Ctrl-C stops the run and deletes the job)\n\n' "$pod"
k logs -f "$pod" | awk '$0 == "K6_SUMMARY_JSON_BEGIN" {h = 1} !h {print; fflush()} $0 == "K6_SUMMARY_JSON_END" {h = 0}' || true

misses=0
while :; do
  phase="$(k get pod "$pod" -o jsonpath='{.status.phase}' 2>/dev/null || true)"
  case "$phase" in
    Succeeded | Failed) break ;;
    "")
      misses=$((misses + 1))
      ((misses < 24)) || die "lost track of pod $pod"
      ;;
    *) misses=0 ;;
  esac
  sleep 5
done
finished=1
exit_code="$(k get pod "$pod" -o jsonpath='{.status.containerStatuses[0].state.terminated.exitCode}')"
reason="$(k get pod "$pod" -o jsonpath='{.status.containerStatuses[0].state.terminated.reason}')"

mkdir -p "$perf_dir/results"
out="$perf_dir/results/$stamp-$scenario"
k logs "$pod" >"$out.log"
# k6 logs to stderr; kubectl merges it into the stream, so its logfmt lines can land inside the JSON block.
awk '$0 == "K6_SUMMARY_JSON_END" {f = 0} f && !/^time="/ {print} $0 == "K6_SUMMARY_JSON_BEGIN" {f = 1}' "$out.log" >"$out.json"
if [[ -s "$out.json" ]]; then
  printf '\nsummary  %s\n' "$out.json"
else
  rm -f "$out.json"
  printf '\nrun.sh: no JSON summary in the log (k6 failed before handleSummary?)\n' >&2
fi
printf 'log      %s\n' "$out.log"

case "$exit_code" in
  0) printf 'PASS: all thresholds green\n' ;;
  99) printf 'FAIL: thresholds crossed (k6 exit code 99)\n' ;;
  "")
    printf 'FAIL: pod %s ended in phase %s without an exit code\n' "$pod" "$phase"
    exit_code=1
    ;;
  *) printf 'FAIL: k6 exited with code %s%s\n' "$exit_code" "${reason:+ ($reason)}" ;;
esac
exit "$exit_code"
