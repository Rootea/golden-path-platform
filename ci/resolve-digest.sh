#!/usr/bin/env bash
# Prints the registry digest (sha256:...) of an image reference. Private images need a registry login first.
set -euo pipefail

docker buildx imagetools inspect "$1" --format '{{json .Manifest}}' | jq -er '.digest'
