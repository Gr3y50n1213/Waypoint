#!/usr/bin/env bash
# The Windows storage node kit, rehearsed whole on one computer (Git Bash): a server and two nodes
# as separate programs, with made-up data in a temporary folder and a port of its own. A copy is
# made and shared out, the server and one node are lost, and the server is got back from the other
# node with only the backup key. It touches no real server and needs no Docker. About 15 minutes.
#
#   deploy/storage/windows/rehearsal.sh <the kit folder make-kit.sh made>
set -uo pipefail
kit=$(cd "${1:?usage: rehearsal.sh <kit folder>}" && pwd)
exe="$kit/waypoint-server.exe"
[ -x "$exe" ] || { echo "no waypoint-server.exe in $kit" >&2; exit 2; }
port=${WP_PORT:-18787}
url=http://127.0.0.1:$port
curl -s -m 3 "$url/v1/manifest" > /dev/null 2>&1 && { echo "port $port is in use" >&2; exit 2; }
# No setting of a real server or node is taken over.
for v in $(env | sed -n 's/^\(WAYPOINT_[A-Z0-9_]*\)=.*/\1/p'); do unset "$v"; done

work=$(mktemp -d)
failed=0
pids=()
ok()   { echo "ok   $*"; }
bad()  { echo "FAIL $*"; failed=1; }
part() { echo; echo "== $* ($(date +%H:%M:%S))"; }
check() { local what=$1; shift; if "$@"; then ok "$what"; else bad "$what"; fi; }
win()  { cygpath -m "$1"; }
stop() { # stop <pid>: the program and what it started
  local w
  w=$(cat "/proc/$1/winpid" 2>/dev/null) && taskkill //F //T //PID "$w" > /dev/null 2>&1
  wait "$1" 2>/dev/null
}
cleanup() {
  for p in "${pids[@]}"; do stop "$p"; done
  if [ "$failed" = 0 ]; then rm -rf "$work"; else echo "left for a look: $work"; fi
}
trap cleanup EXIT
die() { bad "$*"; exit 1; }

export WAYPOINT_BIND=127.0.0.1:$port WAYPOINT_PUBLIC_URL=$url WAYPOINT_ROUTING_SOURCE=off
data() { export WAYPOINT_DATA; WAYPOINT_DATA=$(win "$work/$1"); mkdir -p "$work/$1"; }
wp() { "$exe" "$@" | tr -d '\r'; }
serve() { # serve <log name>
  "$exe" serve > "$work/$1.log" 2>&1 &
  server=$!
  pids+=("$server")
  for _ in $(seq 1 60); do wp health > /dev/null 2>&1 && return 0; sleep 1; done
  tail -n 20 "$work/$1.log"
  return 1
}
invites() { # how many invite codes the database holds
  rm -rf "$work/db" && mkdir -p "$work/db"
  cp "$work/$1"/waypoint.db* "$work/db/" 2>/dev/null
  python -c 'import sqlite3, sys; print(sqlite3.connect(sys.argv[1]).execute("SELECT COUNT(*) FROM invites").fetchone()[0])' \
    "$(win "$work/db/waypoint.db")" | tr -d '\r'
}
parts_line() { # "<held> <of>" of the newest copy in list.txt
  sed -nE 's/^copy made .*: ([0-9]+) of ([0-9]+) parts held.*/\1 \2/p' "$work/list.txt" | head -n 1
}
holders() { grep -cE ' approved .* GB +[1-9][0-9]* parts ' "$work/list.txt"; }
newest_copy() { sed -nE 's/^copy made (.*): [0-9]+ of [0-9]+ parts held.*/\1/p' "$work/list.txt" | head -n 1; }

part "a new server with the pool on"
key=$(wp offsite key 2>/dev/null)
check "a backup key is made" test "${#key}" = 64
export WAYPOINT_POOL=on WAYPOINT_OFFSITE_KEY=$key
data server
serve server || die "the server did not start"
wp admin invite 5 14 > /dev/null 2>&1 || die "could not make invite codes"
before_invites=$(invites server)
node_key=$(wp node-key 2>/dev/null)

part "two nodes: one started as a friend would, with start-node.cmd"
mkdir -p "$work/friend"
cp "$kit/waypoint-server.exe" "$kit/start-node.cmd" "$kit/show-id.cmd" "$work/friend/"
# As a person might save it: Notepad's byte order mark, spaces, quotes, no last line end.
printf '\357\273\277WAYPOINT_STORAGE_CORE = %s \r\n# a note\r\nWAYPOINT_STORAGE_MAX_GB="20"\r\nWAYPOINT_STORAGE_OPERATOR=a friend' \
  "$url" > "$work/friend/node.env"
MSYS_NO_PATHCONV=1 cmd /c "$(cygpath -w "$work/friend/start-node.cmd")" \
  < /dev/null > "$work/node1.log" 2>&1 &
node1=$!
pids+=("$node1")
WAYPOINT_STORAGE_CORE=$url WAYPOINT_STORAGE_MAX_GB=20 WAYPOINT_STORAGE_OPERATOR="someone else" \
  WAYPOINT_STORAGE_DIR=$(win "$work/node2") "$exe" storage > "$work/node2.log" 2>&1 &
node2=$!
pids+=("$node2")
asking=0
for _ in $(seq 1 40); do
  wp pool list > "$work/list.txt" 2>&1
  asking=$(grep -c ' pending ' "$work/list.txt")
  [ "$asking" = 2 ] && break
  sleep 2
done
check "both ask to join (saw $asking)" test "$asking" = 2
for id in $(awk '$2 == "pending" { print $1 }' "$work/list.txt"); do
  wp pool approve "$id" > /dev/null 2>&1 || bad "a node was not approved"
done
shown=$(MSYS_NO_PATHCONV=1 cmd /c "$(cygpath -w "$work/friend/show-id.cmd")" < /dev/null 2>/dev/null |
  tr -d '\r' | grep -E '^[0-9a-f]{16,}$' | head -n 1)
check "show-id.cmd prints an id the server lists" grep -q "^$shown " "$work/list.txt"
[ -n "$shown" ] || bad "show-id.cmd printed no id"

part "a whole copy, held by both"
complete=no
for _ in $(seq 1 80); do
  wp pool list > "$work/list.txt" 2>&1
  read -r held of <<< "$(parts_line)"
  if [ -n "${of:-}" ] && [ "$held" = "$of" ] && [ "$(holders)" = 2 ]; then complete=yes; break; fi
  sleep 15
done
sed 's/^/     /' "$work/list.txt"
check "a complete copy exists and both hold parts of it" test "$complete" = yes
first_copy=$(newest_copy)
check "nothing the friend's computer holds is a readable database" \
  test "$(grep -rlaF 'SQLite format 3' "$work/friend/data" | wc -l)" = 0
mkdir -p "$work/orig"
cp "$work/server"/{opaque-setup.bin,server-identity.bin,name-key.bin} "$work/orig/"

part "the server is lost, and one node with it"
stop "$server"
stop "$node2"
rm -rf "$work/server" "$work/node2"
ok "the server's data and the second node are gone"

part "get it back, from the friend's computer alone (about 6 minutes)"
timeout 1500 "$exe" pool recover "$(win "$work/recovered")" 6 > "$work/recover.log" 2>&1
check "the node sends the backup back" test "$?" = 0
tail -n 8 "$work/recover.log" | sed 's/^/     /'
data server2
"$exe" restore "$(win "$work/recovered")" > "$work/restore.log" 2>&1
check "it restores" test "$?" = 0
serve server2 || die "the restored server did not start"
check "it is the same server (same node key)" test "$(wp node-key 2>/dev/null)" = "$node_key"
for f in opaque-setup.bin server-identity.bin name-key.bin; do
  check "$f is as it was" cmp -s "$work/orig/$f" "$work/server2/$f"
done
after_invites=$(invites server2)
check "the database is back ($after_invites invite codes, was $before_invites)" \
  test "$after_invites" = "$before_invites"
wp pool resume > "$work/resume.log" 2>&1
check "the pool resumes" grep -q 'orders go out again' "$work/resume.log"
rm -rf "$work/recovered"

part "the friend's node carries on: a new copy"
renewed=no
for _ in $(seq 1 60); do
  wp doctor > "$work/doctor.txt" 2>&1
  wp pool list > "$work/list.txt" 2>&1
  copy=$(newest_copy)
  if grep -qE '^ok +storage pool \(on\): .* [1-9][0-9]* complete copies' "$work/doctor.txt" &&
    [ -n "$copy" ] && [ "$copy" != "$first_copy" ] && [ "$(holders)" -ge 1 ]; then
    renewed=yes
    break
  fi
  sleep 15
done
grep 'storage pool' "$work/doctor.txt" | sed 's/^/     /'
check "a new complete copy on the node that is left" test "$renewed" = yes
echo "     the friend's window said:"
tail -n 5 "$work/node1.log" | sed 's/^/       /'

echo
[ "$failed" = 0 ] && echo "RESULT: the Windows kit works." || echo "RESULT: something FAILED (see above)."
exit "$failed"
