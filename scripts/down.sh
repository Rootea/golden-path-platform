#!/usr/bin/env bash
# Reverse of up.sh: bootstrap first (Argo CD cascades app deletion), then the cluster.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
tf() { terraform -chdir="$root/infra/$1" "${@:2}"; }

kubeconfig="$(tf cluster output -raw kubeconfig_path)"
context="$(tf cluster output -raw context_name)"

tf bootstrap destroy -input=false -auto-approve \
  -var "kubeconfig_path=$kubeconfig" \
  -var "kube_context=$context"
tf cluster destroy -input=false -auto-approve
