#!/usr/bin/env bash
# Updates a node to the newest published code, safely: backup first, keep the old image for a
# rollback, rebuild, restart, and check. Run it on the server:
#   deploy/vps/update.sh            do it
#   deploy/vps/update.sh --dry-run  say what it would do, change nothing
# With two or more nodes, update the copies first and the primary last (docs/host-guide.md,
# "Several nodes as one cluster"), one at a time.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
repo=$(cd "$here/../.." && pwd)
dc="$here/dc.sh"
dry=0
[ "${1:-}" = "--dry-run" ] && dry=1
stamp=$(date -u +%Y%m%d-%H%M)

run() { if [ "$dry" = 1 ]; then echo "would run: $*"; else "$@"; fi; }

cd "$repo"
[ -f deploy/.env ] || { echo "No deploy/.env: run deploy/vps/init-env.sh first." >&2; exit 1; }
if [ -n "$(git status --porcelain)" ]; then
  echo "The code folder has local changes. Do not edit the code on the server; undo them first." >&2
  git status --short >&2; exit 1
fi
"$dc" ps --status running --services | grep -qx waypoint \
  || { echo "The node is not running; fix that first (RUNBOOK.md, troubleshooting)." >&2; exit 1; }

echo "1. Backup before the update (kept until you delete it)"
run "$dc" exec -T backup waypoint-server backup "/backups/before-update-$stamp"

echo "2. Keep the current image so it can be put back"
run docker tag waypoint-server:local "waypoint-server:before-update-$stamp"

echo "3. Fetch the newest code"
run git fetch origin main
run git merge --ff-only origin/main

echo "4. Rebuild and restart (the build takes a while; the old node keeps running until it is done)"
run "$dc" up -d --build
# The web front reads its settings file only when it starts, and an update can change that file.
run "$dc" up -d --force-recreate --no-deps caddy

if [ "$dry" = 1 ]; then echo "(dry run: nothing changed)"; exit 0; fi

echo "5. Check"
for _ in $(seq 1 60); do
  [ "$("$dc" ps --status running --format '{{.Health}}' waypoint 2>/dev/null)" = healthy ] && break
  sleep 2
done
if "$here/wp.sh" doctor; then
  echo "Update done. The old image is waypoint-server:before-update-$stamp (delete it with docker rmi after a few days)."
else
  cat >&2 <<MSG
The check above found a problem. To go back:
  docker tag waypoint-server:before-update-$stamp waypoint-server:local
  $dc up -d --no-build
If the new version already changed the database, the old one may refuse to start on it:
then restore /var/backups/waypoint/before-update-$stamp (RUNBOOK.md, "Restoring").
MSG
  exit 1
fi
