#!/usr/bin/env bash
# Points this checkout at your fork: Argo CD sources in gitops/argocd and the tfvars repo URL. Commit and push to the fork, then run scripts/up.sh.
set -euo pipefail
cd "$(dirname "$0")/.."

fork=${1:-}
fork=${fork%.git}
[[ $fork =~ ^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$ ]] || { echo "usage: scripts/use-fork.sh <owner>/<repo>" >&2; exit 2; }

new="https://github.com/$fork"
old=$(sed -nE 's#^gitops_repo_url *= *"(https://github\.com/[^"]+)\.git".*#\1#p' infra/bootstrap/terraform.tfvars.example)
[ -n "$old" ] || { echo "use-fork: gitops_repo_url not found in infra/bootstrap/terraform.tfvars.example" >&2; exit 1; }
[ "$old" != "$new" ] || { echo "already pointing at $new"; exit 0; }

old_re=$(printf '%s' "$old" | sed 's/[.]/\\./g')
echo "$old -> $new"
while IFS= read -r f; do
  sed "s#$old_re#$new#g" "$f" > "$f.tmp" && mv "$f.tmp" "$f" # portable: BSD sed has no plain -i
  echo "  $f"
done < <(grep -rlF "$old" gitops/argocd infra/bootstrap/terraform.tfvars.example infra/bootstrap/terraform.tfvars 2>/dev/null || true)
