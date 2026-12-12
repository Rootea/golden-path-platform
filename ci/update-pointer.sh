#!/usr/bin/env bash
# Writes the image pointer gitops/envs/<env>/<app>.yaml (contract: image.{repository,tag,digest}). No git operations.
# Usage: update-pointer.sh <env> <app> <repository> <tag> <digest>
set -euo pipefail
cd "$(dirname "$0")/.."

env=$1
app=$2
repository=$3
tag=$4
digest=$5

fail() { echo "error: $*" >&2; exit 2; }
[[ $env =~ ^[a-z0-9-]+$ ]] || fail "invalid env: $env"
[[ $app =~ ^[a-z][a-z0-9-]*$ ]] || fail "invalid app: $app"
[[ $repository =~ ^ghcr\.io/[a-z0-9_./-]+$ ]] || fail "invalid repository: $repository"
[[ $tag =~ ^sha-[0-9a-f]{12}$ ]] || fail "invalid tag (want sha-<12 hex>): $tag"
[[ $digest =~ ^sha256:[0-9a-f]{64}$ ]] || fail "invalid digest: $digest"

mkdir -p "gitops/envs/$env"
cat > "gitops/envs/$env/$app.yaml" <<EOF
# Written by ci/update-pointer.sh: dev by platform-ci on main, prod by a promotion PR.
image:
  repository: $repository
  tag: $tag
  digest: $digest
EOF
echo "gitops/envs/$env/$app.yaml -> $repository:$tag@$digest" >&2
