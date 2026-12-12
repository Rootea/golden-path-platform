#!/usr/bin/env bash
# Runs the image under the platform security policy (random UID, GID 0, read-only root, no capabilities,
# no privilege escalation; only the contract's writable paths) and waits for its health endpoint.
# Usage: smoke-test.sh <image-ref> <java|nextjs>
set -euo pipefail

ref=$1
type=$2
case $type in
  java) health=/actuator/health/readiness; writable=(/tmp) ;;
  nextjs) health=/api/health; writable=(/tmp /app/.next/cache) ;;
  *) echo "unknown app type: $type" >&2; exit 2 ;;
esac

tmpfs=()
# exec: an emptyDir allows it, docker's --tmpfs defaults to noexec.
for p in "${writable[@]}"; do tmpfs+=(--tmpfs "$p:rw,exec,size=256m"); done

cid=$(docker run -d --read-only --user 1000750000:0 --cap-drop ALL --security-opt no-new-privileges \
  "${tmpfs[@]}" -e APP_ENV=dev -p 127.0.0.1::8080 "$ref")
trap 'docker rm -f "$cid" >/dev/null' EXIT
# A container that already exited has no published port; the loop below then reports its logs.
port=$(docker port "$cid" 8080/tcp 2>/dev/null | head -n1 || true)
port=${port##*:}

for _ in $(seq 60); do
  if body=$(curl -fs "http://127.0.0.1:$port$health"); then
    echo "$body"
    echo "healthy at $health under the security policy"
    exit 0
  fi
  [ "$(docker inspect -f '{{.State.Running}}' "$cid")" = true ] || break
  sleep 2
done

echo "error: $ref did not become healthy at $health" >&2
docker logs "$cid" >&2 || true
exit 1
