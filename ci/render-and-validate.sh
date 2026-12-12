#!/usr/bin/env bash
# Renders the shared chart the way the apps ApplicationSet does, for every env pointer of each app
# (default: every gitops/apps/*), plus one OpenShift (Route) variant, then validates the output.
# Usage: render-and-validate.sh [app...]   env: RENDER_DIR, K8S_VERSION, IMAGE_PREFIX
set -euo pipefail
cd "$(dirname "$0")/.."

out=${RENDER_DIR:-$(mktemp -d)}
k8s=${K8S_VERSION:-1.37.0} # kind node version, infra/cluster/variables.tf
prefix=${IMAGE_PREFIX:-ghcr.io/rootea/golden-path-platform}
chart=gitops/charts/app
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$out"
rm -f "$out"/*.yaml

status=0
for p in gitops/envs/*/*.yaml; do
  [ -e "$p" ] || continue
  a=$(basename "$p" .yaml)
  if [ ! -f "gitops/apps/$a/platform.yaml" ]; then
    echo "error: $p has no gitops/apps/$a/platform.yaml (the ApplicationSet would create a broken app)" >&2
    status=1
  fi
done

apps=("$@")
if [ ${#apps[@]} -eq 0 ]; then
  for f in gitops/apps/*/platform.yaml; do
    [ -e "$f" ] && apps+=("$(basename "$(dirname "$f")")")
  done
fi
[ ${#apps[@]} -gt 0 ] || { echo "error: no gitops/apps/*/platform.yaml found" >&2; exit 1; }

render() { # app env pointer output [extra helm args]
  helm template "$1" "$chart" -n "$2" --kube-version "$k8s" \
    -f "gitops/apps/$1/platform.yaml" -f "$3" --set environment="$2" "${@:5}" > "$out/$4"
}

for app in "${apps[@]}"; do
  [ -f "gitops/apps/$app/platform.yaml" ] || { echo "error: gitops/apps/$app/platform.yaml not found" >&2; exit 1; }
  # Values merge would let a platform.yaml override platform-owned keys (sizes, probes): only the contract keys pass.
  extra=$(grep -oE '^[A-Za-z_][A-Za-z0-9_-]*:' "gitops/apps/$app/platform.yaml" | tr -d ':' | grep -vxE 'apiVersion|kind|metadata|spec' || true)
  [ -z "$extra" ] || { echo "error: gitops/apps/$app/platform.yaml sets non-contract keys: $extra" >&2; exit 1; }
  pointers=(gitops/envs/*/"$app".yaml)
  if [ ! -e "${pointers[0]}" ]; then
    # First build of a new app: no pointer yet, render dev with a placeholder image.
    mkdir -p "$tmp/dev"
    printf 'image:\n  repository: %s/%s\n  tag: sha-000000000000\n  digest: sha256:%064d\n' "$prefix" "$app" 0 > "$tmp/dev/$app.yaml"
    pointers=("$tmp/dev/$app.yaml")
  fi
  for ptr in "${pointers[@]}"; do
    env=$(basename "$(dirname "$ptr")")
    echo "render $app ($env)"
    render "$app" "$env" "$ptr" "$app-$env.yaml"
  done
  echo "render $app ($env, platform.target=openshift)"
  render "$app" "$env" "$ptr" "$app-$env-openshift.yaml" --set platform.target=openshift
done

K8S_VERSION=$k8s bash ci/validate-manifests.sh "$out"
echo "rendered manifests: $out"
exit "$status"
