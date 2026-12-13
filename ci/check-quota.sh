#!/usr/bin/env bash
# Fails when the worst case of a rollout does not fit the env's ResourceQuota (gitops/platform/tenancy/quota.yaml).
# Per app: max(base, head) limit x (max(base, head) replicas + head surge); an app missing at base uses head values.
# Usage: check-quota.sh <env> [base-ref]
set -euo pipefail
cd "$(dirname "$0")/.."

env=${1:?usage: check-quota.sh <env> [base-ref]}
base=${2:-}
chart=gitops/charts/app
quota_file=gitops/platform/tenancy/quota.yaml
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

fail() { echo "error: $*" >&2; exit 1; }
[[ $env =~ ^[a-z]+$ ]] || fail "invalid env: $env"
[ -f "$quota_file" ] || fail "$quota_file not found"

IFS='|' read -r qcpu qmem < <(awk -v ns="$env" '
  function flush() { if (rq && n == ns && !done) { print cpu "|" mem; done = 1 } rq = 0; n = ""; cpu = ""; mem = "" }
  { sub(/\r$/, "") }
  /^---/ { flush(); next }
  /^kind:[ \t]*ResourceQuota[ \t]*$/ { rq = 1 }
  /^  namespace:/ { n = $2 }
  /^[ \t]+limits\.cpu:/ { cpu = $2 }
  /^[ \t]+limits\.memory:/ { mem = $2 }
  END { flush() }' "$quota_file" | tr -d "\"'") || true
if [ -z "${qcpu}${qmem}" ]; then
  echo "no quota for $env"
  exit 0
fi

milli() { # cpu quantity -> millicores
  if [[ $1 =~ ^[0-9]+m$ ]]; then echo "${1%m}"
  elif [[ $1 =~ ^[0-9]+(\.[0-9]+)?$ ]]; then awk -v q="$1" 'BEGIN { printf "%d", q * 1000 }'
  else fail "unsupported limits.cpu in $quota_file: $1"; fi
}
mebi() { # memory quantity -> Mi
  if [[ $1 =~ ^[0-9]+Mi$ ]]; then echo "${1%Mi}"
  elif [[ $1 =~ ^[0-9]+(\.[0-9]+)?Gi$ ]]; then awk -v q="${1%Gi}" 'BEGIN { printf "%d", q * 1024 }'
  else fail "unsupported limits.memory in $quota_file: $1"; fi
}
[ -z "$qcpu" ] || qcpu=$(milli "$qcpu")
[ -z "$qmem" ] || qmem=$(mebi "$qmem")

if [ -n "$base" ]; then
  git rev-parse -q --verify "$base^{commit}" >/dev/null || fail "unknown base ref: $base"
  mkdir "$tmp/base"
  git archive "$base" gitops | tar -x -C "$tmp/base"
  # The base chart may predate the budget template and its schema key: render it with the head template, unvalidated.
  cp "$chart/templates/budget.yaml" "$tmp/base/$chart/templates/budget.yaml"
  rm -f "$tmp/base/$chart/values.schema.json"
fi

budget() { # root app -> "maxReplicas surge cpuMilli memMi"
  local out
  out=$(helm template "$2" "$1/$chart" -n "$env" -f "$1/gitops/apps/$2/platform.yaml" -f "$1/gitops/envs/$env/$2.yaml" \
    --set environment="$env" --set budgetReport=true --show-only templates/budget.yaml) || fail "helm template failed for $2 ($1)"
  out=$(sed -nE 's/^budget: .* maxReplicas=([0-9]+) surge=([0-9]+) cpuMilli=([0-9]+) memMi=([0-9]+)$/\1 \2 \3 \4/p' <<<"$out")
  [ -n "$out" ] || fail "no budget line for $2 ($1)"
  echo "$out"
}
line() { printf '%-14s %-14s %-14s %-6s %8s %8s\n' "$@"; }

line app base head pods cpu memory
tcpu=0
tmem=0
for p in gitops/envs/"$env"/*.yaml; do
  [ -e "$p" ] || continue
  app=$(basename "$p" .yaml)
  [ -f "gitops/apps/$app/platform.yaml" ] || fail "$p has no gitops/apps/$app/platform.yaml"
  h=$(budget . "$app")
  read -r hmax hsurge hcpu hmem <<<"$h"
  bmax=$hmax bcpu=$hcpu bmem=$hmem bcol=-
  if [ -n "$base" ] && [ -f "$tmp/base/gitops/apps/$app/platform.yaml" ] && [ -f "$tmp/base/$p" ]; then
    b=$(budget "$tmp/base" "$app")
    read -r bmax _ bcpu bmem <<<"$b"
    bcol="${bmax}x${bcpu}m/${bmem}Mi"
  fi
  max=$(( bmax > hmax ? bmax : hmax ))
  cpu=$(( (bcpu > hcpu ? bcpu : hcpu) * (max + hsurge) ))
  mem=$(( (bmem > hmem ? bmem : hmem) * (max + hsurge) ))
  tcpu=$(( tcpu + cpu ))
  tmem=$(( tmem + mem ))
  line "$app" "$bcol" "${hmax}x${hcpu}m/${hmem}Mi" "$max+$hsurge" "${cpu}m" "${mem}Mi"
done
line total "" "" "" "${tcpu}m" "${tmem}Mi"
line "quota $env" "" "" "" "${qcpu:+${qcpu}m}" "${qmem:+${qmem}Mi}"

if { [ -n "$qcpu" ] && [ "$tcpu" -gt "$qcpu" ]; } || { [ -n "$qmem" ] && [ "$tmem" -gt "$qmem" ]; }; then
  fail "worst-case rollout needs ${tcpu}m cpu / ${tmem}Mi memory, quota $env allows ${qcpu:-unlimited}${qcpu:+m} / ${qmem:-unlimited}${qmem:+Mi}"
fi
echo "fits quota $env"
