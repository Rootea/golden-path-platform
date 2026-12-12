#!/usr/bin/env bash
# One-command environment: kind cluster, then Argo CD bootstrap. Bootstrap settings: infra/bootstrap/terraform.tfvars.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
tf() { terraform -chdir="$root/infra/$1" "${@:2}"; }

tf cluster init -input=false
tf cluster apply -input=false -auto-approve

kubeconfig="$(tf cluster output -raw kubeconfig_path)"
context="$(tf cluster output -raw context_name)"

tf bootstrap init -input=false
tf bootstrap apply -input=false -auto-approve \
  -var "kubeconfig_path=$kubeconfig" \
  -var "kube_context=$context"

echo
echo "export KUBECONFIG=\"$kubeconfig\""
tf bootstrap output -raw argocd_port_forward_command; echo
