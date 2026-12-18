#!/usr/bin/env bash
# One-command environment: kind cluster, Argo CD bootstrap, then wait until Argo CD reports every app Synced/Healthy.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
tfvars="$root/infra/bootstrap/terraform.tfvars"
tf() { terraform -chdir="$root/infra/$1" "${@:2}"; }
die() { echo "up: $*" >&2; exit 1; }

for t in terraform docker kubectl; do command -v "$t" >/dev/null || die "missing tool: $t"; done
docker info >/dev/null 2>&1 || die "Docker is not running"
# Kubernetes 1.35+ kubelet refuses cgroup v1 hosts; kubeadm init then fails late with a generic error.
[ "$(docker info --format '{{.CgroupVersion}}')" = 2 ] ||
  die "Docker runs on cgroup v1; switch to v2 (Docker Desktop on WSL2: add 'kernelCommandLine = cgroup_no_v1=all' under [wsl2] in %UserProfile%\\.wslconfig, then 'wsl --shutdown' and restart Docker)"
[ -f "$tfvars" ] || die "copy infra/bootstrap/terraform.tfvars.example to infra/bootstrap/terraform.tfvars first"
if grep -Eq '^[[:space:]]*gitops_repo_private[[:space:]]*=[[:space:]]*true' "$tfvars" && [ -z "${TF_VAR_gitops_repo_token:-}" ]; then
  [ -t 0 ] || die "private GitOps repo: export TF_VAR_gitops_repo_token (read-only token, never written to disk)"
  read -rsp "GitOps repo token (fine-grained, Contents read-only; not echoed, not stored): " TF_VAR_gitops_repo_token
  echo
  [ -n "$TF_VAR_gitops_repo_token" ] || die "empty token"
  export TF_VAR_gitops_repo_token
fi

# Host ports kind binds (defaults as in infra/cluster/variables.tf); a busy or Windows-reserved port otherwise fails late with a generic Docker error.
if ! docker ps --format '{{.Names}}' | grep -qx "${TF_VAR_cluster_name:-case}-control-plane"; then
  reserved="$(netsh.exe int ipv4 show excludedportrange protocol=tcp 2>/dev/null | tr -d '\r' | awk '$1 ~ /^[0-9]+$/ {print $1 "-" $2}' || true)"
  for p in "${TF_VAR_http_host_port:-8080}" "${TF_VAR_https_host_port:-8443}" "${TF_VAR_api_server_port:-26443}"; do
    hint="pick another with TF_VAR_http_host_port / TF_VAR_https_host_port / TF_VAR_api_server_port"
    (exec 3<>"/dev/tcp/127.0.0.1/$p") 2>/dev/null && die "host port $p is in use; $hint"
    for r in $reserved; do
      [ "$p" -ge "${r%-*}" ] && [ "$p" -le "${r#*-}" ] && die "host port $p is in a Windows-reserved range ($r); $hint"
    done
  done
fi

tf cluster init -input=false
tf cluster apply -input=false -auto-approve

kubeconfig="$(tf cluster output -raw kubeconfig_path)"
context="$(tf cluster output -raw context_name)"

tf bootstrap init -input=false
tf bootstrap apply -input=false -auto-approve \
  -var "kubeconfig_path=$kubeconfig" \
  -var "kube_context=$context"

export KUBECONFIG="$kubeconfig"
echo "up: waiting for Argo CD applications (timeout 20 min)"
deadline=$((SECONDS + 1200))
while :; do
  status="$(kubectl --context "$context" -n argocd get applications.argoproj.io \
    -o jsonpath='{range .items[*]}{.metadata.name}={.status.sync.status}/{.status.health.status}{"\n"}{end}' 2>/dev/null || true)"
  total="$(printf '%s\n' "$status" | grep -c . || true)"
  pending="$(printf '%s\n' "$status" | grep . | grep -vc '=Synced/Healthy$' || true)"
  if [ "$total" -gt 1 ] && [ "$pending" -eq 0 ]; then break; fi
  [ "$SECONDS" -lt "$deadline" ] || { printf '%s\n' "$status" >&2; die "applications not healthy in time"; }
  echo "up: $((total - pending))/$total healthy"
  sleep 15
done
printf '%s\n' "$status"

cat <<EOF

export KUBECONFIG="$kubeconfig"
Argo CD  http://argocd.localtest.me:8080  user admin, password: $(tf bootstrap output -raw argocd_admin_password_command)
Grafana  http://grafana.localtest.me:8080  user admin, password: kubectl -n monitoring get secret monitoring-grafana -o jsonpath='{.data.admin-password}' | base64 -d
Portal   http://portal.dev.localtest.me:8080  http://portal.prod.localtest.me:8080
EOF
