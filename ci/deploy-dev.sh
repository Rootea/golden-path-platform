#!/usr/bin/env bash
# Commits the dev image pointer to the GitOps branch. Safe against concurrent writers (rebase + retry) and
# out-of-order runs (never replaces a newer commit's image with an older one). Needs full history and push rights.
# Usage: deploy-dev.sh <app> <repository> <tag> <digest>   env: GITOPS_BRANCH (default main)
set -euo pipefail
cd "$(dirname "$0")/.."

app=$1
repository=$2
tag=$3
digest=$4
branch=${GITOPS_BRANCH:-main}
file=gitops/envs/dev/$app.yaml

older() { # true if the commit behind tag $1 is a strict ancestor of the commit behind tag $2
  local a b
  a=$(git rev-parse -q --verify "${1#sha-}^{commit}") || return 1
  b=$(git rev-parse -q --verify "${2#sha-}^{commit}") || return 1
  [ "$a" != "$b" ] && git merge-base --is-ancestor "$a" "$b"
}

git fetch -q origin "$branch"
git checkout -q -B "$branch" "origin/$branch"

current=$(grep -oE 'sha-[0-9a-f]{12}' "$file" 2>/dev/null || true)
if [ -n "$current" ] && older "$tag" "$current"; then
  echo "dev already runs $app $current, which is newer than $tag; nothing to do"
  exit 0
fi

bash ci/update-pointer.sh dev "$app" "$repository" "$tag" "$digest"
git add "$file"
if git diff --cached --quiet; then
  echo "dev pointer already at $tag"
  exit 0
fi
git commit -q -m "chore(gitops): deploy $app $tag to dev"

for attempt in 1 2 3 4 5; do
  if git push -q origin "HEAD:$branch"; then
    echo "pushed: $(git log -1 --format='%h %s')"
    exit 0
  fi
  [ "$attempt" -lt 5 ] || break
  sleep $((attempt * 3))
  git pull -q --rebase origin "$branch"
done
echo "error: could not push the dev pointer after 5 attempts" >&2
exit 1
