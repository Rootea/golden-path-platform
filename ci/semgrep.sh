#!/usr/bin/env bash
# Semgrep CE scan of one app (source + Dockerfile). Fails on ERROR/HIGH/CRITICAL findings; writes JSON + SARIF.
# Usage: semgrep.sh <app-path> <java|nextjs> <out-dir>
set -euo pipefail
cd "$(dirname "$0")/.."

path=$1
type=$2
out=$3
image=semgrep/semgrep:1.189.0@sha256:2408c330d17e5454690bb878ecbe48161ca20dca131c763128f0dc4b01e27d40

case $type in
  java) configs=(p/java) ;;
  nextjs) configs=(p/javascript p/react) ;;
  *) echo "unknown app type: $type" >&2; exit 2 ;;
esac
configs+=(p/dockerfile p/secrets)
args=()
for c in "${configs[@]}"; do args+=(--config "$c"); done

mkdir -p "$out"
out=$(cd "$out" && pwd)
docker run --rm -v "$PWD:/src" -v "$out:/out" -w /src "$image" \
  semgrep scan "${args[@]}" --oss-only --metrics off --disable-version-check \
  --json-output /out/semgrep.json --sarif-output /out/semgrep.sarif "$path"

# Semgrep maps legacy ERROR to HIGH; CRITICAL is the only level above it.
blocking='select(.extra.severity | IN("ERROR", "HIGH", "CRITICAL"))'
line='"\(.extra.severity) \(.check_id) \(.path):\(.start.line)"'
total=$(jq '.results | length' "$out/semgrep.json")
blocked=$(jq "[.results[] | $blocking] | length" "$out/semgrep.json")
printf 'total=%s\nblocking=%s\n' "$total" "$blocked" > "$out/counts.env"
jq -r ".results[] | $blocking | $line" "$out/semgrep.json"
echo "semgrep: $total findings, $blocked blocking (ERROR/HIGH/CRITICAL)"
[ "$blocked" -eq 0 ]
