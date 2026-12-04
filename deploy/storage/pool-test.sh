#!/usr/bin/env bash
# A server and three storage nodes as real, separate programs on a THROWAWAY machine, following
# docs/storage-node.md: switch the pool on, approve the nodes, wait for a whole copy, then lose the
# server and one node, get the server back from the other two with only the backup key, and see it
# make a new copy on them. It deletes Docker volumes, so it refuses to run unless told the machine
# is disposable:
#
#   sudo WAYPOINT_DISPOSABLE_MACHINE=yes deploy/storage/pool-test.sh <folder holding a public copy>
#
# What differs from real use: everything is on one machine, so the nodes use its own network to
# reach the server at http://127.0.0.1:8787 (the one plain address a node accepts), and the
# recovery waits 6 minutes where the guide's command waits 15.
set -uo pipefail

if [ "${WAYPOINT_DISPOSABLE_MACHINE:-}" != yes ]; then
  echo "refusing: this deletes Docker volumes." >&2
  echo "Run it only on a throwaway machine, with WAYPOINT_DISPOSABLE_MACHINE=yes." >&2
  exit 2
fi
[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 2; }
if docker volume inspect deploy_waypoint-data > /dev/null 2>&1; then
  echo "refusing: a Waypoint server's data is already on this machine (deploy_waypoint-data)." >&2
  exit 2
fi
[ $# -eq 1 ] && [ -d "$1/.git" ] || { echo "usage: $0 <folder holding a public copy>" >&2; exit 2; }

src=$(cd "$1" && pwd)
work=$(mktemp -d)
chmod 755 "$work"
failed=0
ok()   { echo "ok   $*"; }
bad()  { echo "FAIL $*"; failed=1; }
die()  { echo "FAIL $*"; exit 1; }
part() { echo; echo "== $* ($(date -u +%H:%M:%S))"; }
check() { local what=$1; shift; if "$@"; then ok "$what"; else bad "$what"; fi; }

git config --system --add safe.directory '*'
git clone -q "$src" "$work/code" || die "could not copy the code"
cd "$work/code" || die "no code folder"

core() { docker compose -f deploy/docker-compose.yml "$@"; }
wp()   { core exec -T waypoint waypoint-server "$@"; }
node() { # node <number> compose arguments...
  local n=$1
  shift
  docker compose -p "wpnode$n" -f deploy/storage/docker-compose.yml -f "$work/node$n.yml" "$@"
}
healthy() {
  for _ in $(seq 1 90); do
    [ "$(core ps --format '{{.Health}}' waypoint 2>/dev/null)" = healthy ] && return 0
    sleep 2
  done
  return 1
}
settings() { # a new server's deploy/.env, with the extra lines given
  cp deploy/.env.example deploy/.env
  install -d -o 10001 -g 10001 -m 700 "$work/backups"
  printf '%s\n' "WAYPOINT_BACKUP_DIR=$work/backups" "WAYPOINT_PUBLIC_URL=http://127.0.0.1:8787" \
    "WAYPOINT_MAP_SOURCE=" "WAYPOINT_TILE_SOURCE=" "$@" >> deploy/.env
}
invites() { # how many invite codes the database in the running server holds
  rm -rf "$work/db"
  mkdir -p "$work/db"
  for f in waypoint.db waypoint.db-wal; do docker cp "deploy-waypoint-1:/data/$f" "$work/db/" 2>/dev/null; done
  python3 -c 'import sqlite3, sys; print(sqlite3.connect(sys.argv[1]).execute("SELECT COUNT(*) FROM invites").fetchone()[0])' \
    "$work/db/waypoint.db"
}
newest_copy() { # when the newest copy in $work/list.txt was made
  sed -nE 's/^copy made (.*): [0-9]+ of [0-9]+ parts held.*/\1/p' "$work/list.txt" | head -n 1
}

part "the server, with the pool on (storage-node.md, Switch it on)"
printf '%s\n' "WAYPOINT_STORAGE_CORE=http://127.0.0.1:8787" "WAYPOINT_STORAGE_MAX_GB=20" \
  "WAYPOINT_STORAGE_OPERATOR=someone" > deploy/storage/node.env
for n in 1 2 3; do
  echo "WAYPOINT_STORAGE_OPERATOR=volunteer $n" > "$work/node$n.env"
  printf '%s\n' "services:" "  storage:" "    network_mode: host" "    env_file:" \
    "      - $work/node$n.env" > "$work/node$n.yml"
done
settings
core build > "$work/build.log" 2>&1 || { tail -n 40 "$work/build.log"; die "build failed"; }
node 1 build > "$work/node-build.log" 2>&1 || { tail -n 30 "$work/node-build.log"; die "the node did not build"; }
key=$(core run --rm -T waypoint offsite key 2>/dev/null | tr -d '\r\n')
check "a backup key is made" test "${#key}" = 64
settings "WAYPOINT_POOL=on" "WAYPOINT_OFFSITE_KEY=$key"
core up -d > "$work/up.log" 2>&1 || { tail -n 20 "$work/up.log"; die "the server did not start"; }
# The server makes its first copy a minute after it starts. Nodes approved before that are in it,
# as nodes approved on earlier days would be in any later copy.
started=$(date +%s)
for _ in $(seq 1 60); do wp health > /dev/null 2>&1 && break; sleep 1; done
wp health > /dev/null 2>&1 || die "the server did not become healthy"
ok "the server is healthy"
# Made now, so the first copy holds them.
wp admin invite 5 14 > /dev/null 2>&1 || die "could not make invite codes"
before_invites=$(invites)
node_key=$(wp node-key 2>/dev/null)

part "three storage nodes (Set it up, steps 2 to 5)"
for n in 1 2 3; do node "$n" up -d > "$work/node$n.log" 2>&1 || die "node $n did not start"; done
asking=0
for _ in $(seq 1 30); do
  wp pool list > "$work/list.txt" 2>&1
  asking=$(grep -c ' pending ' "$work/list.txt")
  [ "$asking" = 3 ] && break
  sleep 2
done
check "all three ask to join (saw $asking)" test "$asking" = 3
for id in $(awk '$2 == "pending" { print $1 }' "$work/list.txt"); do
  wp pool approve "$id" > /dev/null 2>&1 || bad "a node was not approved"
done
echo "     approved $(( $(date +%s) - started )) s after the server started"
for n in 1 2 3; do
  id=$(node "$n" run --rm -T storage storage id 2>/dev/null | tail -n 1 | tr -d '\r')
  check "node $n prints the id it was listed by (step 4)" grep -q "^$id " "$work/list.txt"
done

part "a whole copy, held by all three"
complete=no
for _ in $(seq 1 80); do
  wp pool list > "$work/list.txt" 2>&1
  read -r held parts <<< "$(sed -nE 's/^copy made .*: ([0-9]+) of ([0-9]+) parts held.*/\1 \2/p' "$work/list.txt" | head -n 1)"
  holders=$(grep -cE ' approved .* GB +[1-9][0-9]* parts ' "$work/list.txt")
  if [ -n "${parts:-}" ] && [ "$held" = "$parts" ] && [ "$holders" = 3 ]; then complete=yes; break; fi
  sleep 15
done
sed 's/^/     /' "$work/list.txt"
check "a complete copy exists and all three hold parts of it" test "$complete" = yes
first_copy=$(newest_copy)
wp doctor 2>/dev/null | grep 'storage pool' | sed 's/^/     /'

part "what the nodes hold cannot be read"
for n in 1 2 3; do
  seen=$(docker run --rm -v "wpnode${n}_pool-data:/d:ro" debian:bookworm-slim \
    sh -c "grep -rlaF 'SQLite format 3' /d | wc -l; find /d -type f | wc -l" | tr '\n' ' ')
  read -r readable files <<< "$seen"
  check "node $n: $files files, none of them a readable database" test "$readable" = 0
done
mkdir -p "$work/orig"
for f in opaque-setup.bin server-identity.bin name-key.bin; do docker cp "deploy-waypoint-1:/data/$f" "$work/orig/"; done

part "the server is lost, and one node with it"
core down -v > "$work/down.log" 2>&1 || die "could not remove the server"
node 3 down -v > "$work/down3.log" 2>&1 || die "could not remove node 3"
rm -rf "$work/backups" deploy/.env
ok "the server's data, its backups, its settings and node 3 are gone"

part "get it back (storage-node.md, The server is lost)"
settings "WAYPOINT_OFFSITE_KEY=$key" "WAYPOINT_POOL=on"
timeout 1500 docker compose -f deploy/docker-compose.yml run --rm -T --service-ports waypoint \
  pool recover /data/recovered 6 > "$work/recover.log" 2>&1
check "the nodes send the backup back" test "$?" = 0
tail -n 12 "$work/recover.log" | sed 's/^/     /'
core run --rm -T waypoint restore /data/recovered > "$work/restore.log" 2>&1
check "it restores" test "$?" = 0
tail -n 6 "$work/restore.log" | sed 's/^/     /'
core up -d > "$work/up2.log" 2>&1 || bad "the restored server did not start"
healthy || bad "the restored server is not healthy"
check "it is the same server (same node key)" test "$(wp node-key 2>/dev/null)" = "$node_key"
for f in opaque-setup.bin server-identity.bin name-key.bin; do
  docker cp "deploy-waypoint-1:/data/$f" "$work/$f.back" 2>/dev/null
  check "$f is as it was" cmp -s "$work/orig/$f" "$work/$f.back"
done
after_invites=$(invites)
check "the database is back ($after_invites invite codes, was $before_invites)" \
  test "$after_invites" = "$before_invites"
wp pool list > "$work/list.txt" 2>&1
sed 's/^/     /' "$work/list.txt"
check "the restored server knows the three nodes as approved" \
  test "$(grep -c ' approved ' "$work/list.txt")" = 3
wp pool resume > "$work/resume.log" 2>&1
check "the pool resumes" grep -q 'orders go out again' "$work/resume.log"
core run --rm -T --entrypoint rm waypoint -rf /data/recovered > "$work/rm.log" 2>&1
check "the opened backup is deleted (step 5)" test "$?" = 0

part "the nodes carry on: a new copy on the two that are left"
renewed=no
for _ in $(seq 1 60); do
  wp doctor > "$work/doctor.txt" 2>&1
  wp pool list > "$work/list.txt" 2>&1
  copy=$(newest_copy)
  if grep -qE '^ok +storage pool \(on\): .* [1-9][0-9]* complete copies' "$work/doctor.txt" \
    && [ -n "$copy" ] && [ "$copy" != "$first_copy" ] \
    && [ "$(grep -cE ' approved .* GB +[1-9][0-9]* parts ' "$work/list.txt")" -ge 2 ]; then
    renewed=yes
    break
  fi
  sleep 15
done
grep 'storage pool' "$work/doctor.txt" | sed 's/^/     /'
sed 's/^/     /' "$work/list.txt"
check "a new complete copy, held by the two left (got $renewed)" test "$renewed" = yes
for n in 1 2; do
  node "$n" logs --no-color --tail 6 storage > "$work/n$n.log" 2>&1
  echo "     node $n said:"
  sed 's/^/       /' "$work/n$n.log"
done

for n in 1 2; do node "$n" down -v > /dev/null 2>&1; done
core down -v > /dev/null 2>&1
echo
[ "$failed" = 0 ] && echo "RESULT: the pool works." || echo "RESULT: something FAILED (see above)."
rm -rf "$work"
exit "$failed"
