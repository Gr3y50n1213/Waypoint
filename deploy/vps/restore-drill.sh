#!/usr/bin/env bash
# Restore drill: proves a backup folder can really be turned back into a working server, without
# touching the live one. Run it on the server (or any computer with Docker) now and then, and
# after every change to how backups are made. A backup that has never been restored is a hope.
#
#   deploy/vps/restore-drill.sh <backup folder> [expected node key]
#
# What it does: makes a throwaway Docker volume, restores the folder into it, starts a scratch
# server on it (no ports published, no internet address), checks it answers, opens its database
# and secrets, prints the counts, and removes everything it made. The optional node key (the
# output of `waypoint-server node-key` on the live node) proves the restored server is the same
# server, not just any server.
set -euo pipefail

if [ $# -lt 1 ] || [ $# -gt 2 ]; then
  echo "usage: $0 <backup folder> [expected node key]" >&2
  exit 2
fi
folder=$(cd "$1" && pwd)
expect_key=${2:-}
image=${WAYPOINT_IMAGE:-waypoint-server:local}
id="waypoint-drill-$$"
failed=0

say() { printf '%s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; failed=1; }
cleanup() {
  docker rm -f "$id" >/dev/null 2>&1 || true
  docker volume rm -f "$id" >/dev/null 2>&1 || true
}
trap cleanup EXIT

for f in waypoint.db opaque-setup.bin; do
  [ -f "$folder/$f" ] || { say "FAIL $folder has no $f: this is not a Waypoint backup"; exit 1; }
done
docker image inspect "$image" >/dev/null 2>&1 || {
  say "FAIL the image $image does not exist here; build it first (docs/host-guide.md)"; exit 1; }

say "1. Restoring $(basename "$folder") into a scratch volume"
docker volume create "$id" >/dev/null
docker run --rm --network none -e WAYPOINT_DATA=/data -v "$id":/data -v "$folder":/restore:ro \
  "$image" restore /restore || { say "FAIL the restore command failed"; exit 1; }

say "2. Starting a scratch server on the restored data"
docker run -d --name "$id" --network none -e WAYPOINT_DATA=/data -e WAYPOINT_BIND=127.0.0.1:8787 \
  -e WAYPOINT_CLIENT_IP_HEADER=x-real-ip \
  -v "$id":/data --read-only --tmpfs /tmp --cap-drop ALL \
  --security-opt no-new-privileges:true "$image" serve >/dev/null
up=0
for _ in $(seq 1 30); do
  if docker exec "$id" waypoint-server health >/dev/null 2>&1; then up=1; break; fi
  sleep 1
done
if [ "$up" = 1 ]; then say "ok   the scratch server answers its health check"
else bad "the scratch server did not become healthy"; docker logs "$id" 2>&1 | tail -n 5; fi

say "3. Checks (the line about the public address does not apply to a scratch server)"
doctor=$(docker exec "$id" waypoint-server doctor 2>&1 || true)
printf '%s\n' "$doctor" | grep -v 'WAYPOINT_PUBLIC_URL is not set' | sed 's/^/     /'
if printf '%s\n' "$doctor" | grep -v 'WAYPOINT_PUBLIC_URL is not set' | grep -q '^FIX'; then
  bad "the checks above found a problem"
fi

say "4. What the backup holds (counts only)"
docker exec "$id" waypoint-server stats 2>&1 | sed 's/^/     /' || bad "stats failed"

if [ -n "$expect_key" ]; then
  got=$(docker exec "$id" waypoint-server node-key 2>/dev/null || true)
  if [ "$got" = "$expect_key" ]; then say "ok   the restored server has the expected node key (same server)"
  else bad "the node key differs from the expected one: this backup is of a different server"; fi
fi

if [ "$failed" = 0 ]; then say "RESULT: the backup restores into a working server."
else say "RESULT: the drill FAILED. Do not trust this backup."; fi
exit "$failed"
