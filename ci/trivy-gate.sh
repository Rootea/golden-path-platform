#!/usr/bin/env bash
# Pre-push scan: fails only on a CRITICAL with a fix available; HIGH and unfixed CRITICAL are reported, not blocking.
set -euo pipefail

ref=$1
out=$2
mkdir -p "$out"

trivy image --quiet --image-src docker --scanners vuln --severity HIGH,CRITICAL \
  --format json --output "$out/trivy.json" "$ref"
trivy convert --format table "$out/trivy.json"

count() { jq "[.Results[]?.Vulnerabilities[]? | select($1)] | length" "$out/trivy.json"; }
high=$(count '.Severity == "HIGH"')
critical=$(count '.Severity == "CRITICAL"')
fixable=$(count '.Severity == "CRITICAL" and (.FixedVersion // "") != ""')
printf 'high=%s\ncritical=%s\ncritical_fixable=%s\n' "$high" "$critical" "$fixable" | tee "$out/counts.env"

if [ "$fixable" -gt 0 ]; then
  echo "error: $fixable CRITICAL vulnerabilities have a fixed version available; update the base image or dependency" >&2
  exit 1
fi
