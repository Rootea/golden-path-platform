#!/usr/bin/env bash
# Installs pinned, checksum-verified CI tools for linux-amd64.
# Usage: install-tools.sh <bin-dir> <helm|kubeconform|trivy|hadolint>...
set -euo pipefail

bin=$1
shift
mkdir -p "$bin"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

fetch() { # url sha256 file
  curl -fsSL --retry 3 -o "$tmp/$3" "$1"
  echo "$2  $tmp/$3" | sha256sum -c --quiet -
}

for tool in "$@"; do
  case $tool in
    helm) # Same Helm as Argo CD v3.6.4 (hack/tool-versions.sh), so CI renders what Argo CD renders.
      fetch https://get.helm.sh/helm-v4.3.2-linux-amd64.tar.gz \
        d1c0278d46beab79582d7e50f5b3dc206944ba8e577cde618513fd07daa53983 helm.tgz
      tar -xzf "$tmp/helm.tgz" -C "$tmp" linux-amd64/helm
      install -m 0755 "$tmp/linux-amd64/helm" "$bin/helm"
      ;;
    kubeconform)
      fetch https://github.com/yannh/kubeconform/releases/download/v0.8.0/kubeconform-linux-amd64.tar.gz \
        9bc2bffbf71f261128533edaf912153948b7ff238f9a531ae6d34466ec287883 kubeconform.tgz
      tar -xzf "$tmp/kubeconform.tgz" -C "$bin" kubeconform
      ;;
    trivy)
      fetch https://github.com/aquasecurity/trivy/releases/download/v0.77.0/trivy_0.77.0_Linux-64bit.tar.gz \
        c9504e6ff8184b91e8e7266c84ad8538f76347f1e5488e07cb083855883cd9a6 trivy.tgz
      tar -xzf "$tmp/trivy.tgz" -C "$bin" trivy
      ;;
    hadolint)
      fetch https://github.com/hadolint/hadolint/releases/download/v2.16.1/hadolint-linux-x86_64 \
        a61d39d96e6567f80066a978f37374116392ebae7024f1e09130eb1c96402244 hadolint
      install -m 0755 "$tmp/hadolint" "$bin/hadolint"
      ;;
    *)
      echo "unknown tool: $tool" >&2
      exit 2
      ;;
  esac
done
