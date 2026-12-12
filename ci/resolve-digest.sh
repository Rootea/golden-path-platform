#!/usr/bin/env bash
# Prints the registry digest (sha256:...) of an image reference. Private images need a registry login first.
# Usage: resolve-digest.sh <repository:tag>
set -euo pipefail

docker buildx imagetools inspect "$1" --format '{{json .Manifest}}' | jq -er '.digest'
