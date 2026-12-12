#!/usr/bin/env bash
# Prepares a prod promotion: copies the dev pointer (or an explicit tag, digest resolved from the registry) into
# gitops/envs/prod/<app>.yaml, validates the render and pushes branch promote/<app>-<tag>. Opening the PR is left
# to the CI tool. Prints key=value results on stdout; logs go to stderr. Needs full history and push rights.
# Usage: promote.sh <app> <repository> [tag]
set -euo pipefail
cd "$(dirname "$0")/.."
exec 3>&1 1>&2

app=$1
repository=$2
tag=${3:-}
dev=gitops/envs/dev/$app.yaml
prod=gitops/envs/prod/$app.yaml

older() { # true if the commit behind tag $1 is a strict ancestor of the commit behind tag $2
  local a b
  a=$(git rev-parse -q --verify "${1#sha-}^{commit}") || return 1
  b=$(git rev-parse -q --verify "${2#sha-}^{commit}") || return 1
  [ "$a" != "$b" ] && git merge-base --is-ancestor "$a" "$b"
}

[ -f "gitops/apps/$app/platform.yaml" ] || { echo "error: unknown app $app (no gitops/apps/$app/platform.yaml)"; exit 2; }

if [ -z "$tag" ]; then
  [ -f "$dev" ] || { echo "error: $dev not found, nothing to promote"; exit 1; }
  tag=$(grep -oE 'sha-[0-9a-f]{12}' "$dev")
  digest=$(grep -oE 'sha256:[0-9a-f]{64}' "$dev")
  src="dev pointer"
else
  [[ $tag =~ ^sha-[0-9a-f]{12}$ ]] || { echo "error: tag must look like sha-<12 hex>: $tag"; exit 2; }
  digest=$(bash ci/resolve-digest.sh "$repository:$tag")
  src="registry"
fi

current=$(grep -oE 'sha-[0-9a-f]{12}' "$prod" 2>/dev/null || true)
if [ "$current" = "$tag" ]; then
  echo "prod already runs $app $tag"
  echo "changed=false" >&3
  exit 0
fi
if [ -n "$current" ] && older "$tag" "$current"; then
  action=rollback
  title="chore(gitops): roll back $app to $tag in prod"
else
  action=promote
  title="chore(gitops): promote $app $tag to prod"
fi

bash ci/update-pointer.sh prod "$app" "$repository" "$tag" "$digest"
bash ci/render-and-validate.sh "$app"

branch=promote/$app-$tag
git checkout -q -B "$branch"
git add "$prod"
git commit -q -m "$title"
git push -q --force origin "HEAD:refs/heads/$branch"

printf '%s\n' changed=true "branch=$branch" "action=$action" "title=$title" "tag=$tag" "digest=$digest" \
  "from=${current:-none}" "source=$src" >&3
