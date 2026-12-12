#!/usr/bin/env bash
# Validates Kubernetes manifests under the given paths with kubeconform. YAML files without top-level
# apiVersion and kind (Helm values files) are skipped. Schema sources are pinned by commit.
# Usage: validate-manifests.sh <path>...   env: K8S_VERSION
set -euo pipefail

k8s=${K8S_VERSION:-1.37.0} # kind node version, infra/cluster/variables.tf
k8s_schemas='https://raw.githubusercontent.com/yannh/kubernetes-json-schema/8f3a9bddccbbf525cf0ec3580f752659011e1fa8/{{.NormalizedKubernetesVersion}}-standalone{{.StrictSuffix}}/{{.ResourceKind}}{{.KindSuffix}}.json'
crd_schemas='https://raw.githubusercontent.com/datreeio/CRDs-catalog/d2e317b7e8745be8edec578f8fab731be1a4a345/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'
# Route is a built-in OpenShift API, not a CRD, so the CRDs-catalog has no schema for it.
openshift_schemas='https://raw.githubusercontent.com/melmorabity/openshift-json-schemas/62ad608b18edcd8ef4b6dd3741fc36115813fd18/v4.20-standalone{{.StrictSuffix}}/{{.ResourceKind}}{{.KindSuffix}}.json'

for p in "$@"; do
  [ -e "$p" ] || { echo "error: $p not found" >&2; exit 1; }
done

files=()
while IFS= read -r -d '' f; do
  if grep -q '^apiVersion:' "$f" && grep -q '^kind:' "$f"; then
    files+=("$f")
  else
    echo "skip (no apiVersion/kind): $f"
  fi
done < <(find "$@" -type f \( -name '*.yaml' -o -name '*.yml' \) -print0 | sort -z)
[ ${#files[@]} -gt 0 ] || { echo "error: no manifests under $*" >&2; exit 1; }

kubeconform -strict -summary -kubernetes-version "$k8s" \
  -schema-location "$k8s_schemas" -schema-location "$crd_schemas" -schema-location "$openshift_schemas" \
  "${files[@]}"
