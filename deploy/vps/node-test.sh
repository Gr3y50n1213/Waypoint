#!/usr/bin/env bash
# Starts a whole node the way RUNBOOK.md does, on a THROWAWAY machine that boot-test.sh has just
# set up, and checks it from the outside: HTTPS, the open ports, who the rate limits count, what is
# written to the logs, a backup and its restore drill, a restart, an update, and a restore onto an
# empty node. It deletes Docker volumes and replaces /opt/waypoint, so it refuses to run unless told
# the machine is disposable:
#
#   sudo WAYPOINT_DISPOSABLE_MACHINE=yes deploy/vps/node-test.sh <folder holding a public copy>
#
# The one difference from a real node: the name ends in .localhost, so the web front makes the
# certificate with its own test authority and never asks a public one.
set -uo pipefail

if [ "${WAYPOINT_DISPOSABLE_MACHINE:-}" != yes ]; then
  echo "refusing: this deletes Docker volumes and replaces /opt/waypoint." >&2
  echo "Run it only on a throwaway machine, with WAYPOINT_DISPOSABLE_MACHINE=yes." >&2
  exit 2
fi
[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 2; }
[ $# -eq 1 ] && [ -d "$1/.git" ] || { echo "usage: $0 <folder holding a public copy>" >&2; exit 2; }
id waypoint > /dev/null 2>&1 || { echo "run boot-test.sh first (no user waypoint)" >&2; exit 2; }

src=$(cd "$1" && pwd)
app=/opt/waypoint
origin=/srv/waypoint-origin.git
domain=node.waypoint.localhost
# init-env.sh refuses a .localhost name, so it is given this one and the name is changed after.
given=node.waypoint.internal
limit=15
work=$(mktemp -d)
chmod 755 "$work"
failed=0
ok()   { echo "ok   $*"; }
bad()  { echo "FAIL $*"; failed=1; }
die()  { echo "FAIL $*"; exit 1; }
part() { echo; echo "== $*"; }
check() { local what=$1; shift; if "$@"; then ok "$what"; else bad "$what"; fi; }

# Run as the operator, in the code folder, as the runbook's commands are.
op() { su waypoint -c "cd $app && $*"; }

healthy() {
  for _ in $(seq 1 90); do
    [ "$(op "deploy/vps/dc.sh ps --format '{{.Health}}' waypoint" 2>/dev/null)" = healthy ] && return 0
    sleep 2
  done
  return 1
}
fetch_ca() { # the web front's test authority, new each time its volume is new
  for _ in $(seq 1 30); do
    op "deploy/vps/dc.sh exec -T caddy cat /data/caddy/pki/authorities/local/root.crt" > "$work/root.crt" 2>/dev/null
    [ -s "$work/root.crt" ] && return 0
    sleep 2
  done
  return 1
}

# Two outside networks (1 and 2), each with its own IPv4 and IPv6 address, joined to this machine
# by a cable of their own: to the node they look like two phones on two networks.
outside() {
  local n
  for n in 1 2; do
    ip netns add "wp$n"
    ip link add "wpveth$n" type veth peer name eth0 netns "wp$n"
    ip addr add "10.201.$n.1/24" dev "wpveth$n"
    ip -6 addr add "fd00:201:$n::1/64" dev "wpveth$n" nodad
    ip link set "wpveth$n" up
    ip netns exec "wp$n" ip link set lo up
    ip netns exec "wp$n" ip addr add "10.201.$n.2/24" dev eth0
    ip netns exec "wp$n" ip -6 addr add "fd00:201:$n::2/64" dev eth0 nodad
    ip netns exec "wp$n" ip link set eth0 up
  done
}
web() { # web <network> <4|6> curl arguments...
  local n=$1 fam=$2 to
  shift 2
  to="10.201.$n.1"
  [ "$fam" = 6 ] && to="[fd00:201:$n::1]"
  ip netns exec "wp$n" curl -sS --max-time 10 --cacert "$work/root.crt" \
    --resolve "$domain:443:$to" --resolve "$domain:80:$to" "$@"
}
code() { # code <network> <4|6> extra curl arguments...  -> the status of the health address
  local n=$1 fam=$2
  shift 2
  web "$n" "$fam" -o /dev/null -w '%{http_code}' "$@" "https://$domain/v1/health" 2>/dev/null || true
}
answers() { # answers <4|6>: the node answers "ok" through HTTPS from outside
  for _ in $(seq 1 45); do
    [ "$(web 1 "$1" "https://$domain/v1/health" 2>/dev/null)" = ok ] && return 0
    sleep 2
  done
  return 1
}
logs() { op "deploy/vps/dc.sh logs --no-color caddy waypoint backup" 2>&1; }
# What must never be in a log: an outside address, a forged one, or the path someone asked for.
private_words='10\.201\.[0-9]|fd00:201:|203\.0\.113\.|kit-secret-path'
logs_are_clean() { # logs_are_clean <when>
  logs > "$work/logs.txt"
  if grep -Eq "$private_words" "$work/logs.txt"; then
    bad "$1: the logs hold an address or a requested path:"
    grep -E "$private_words" "$work/logs.txt" | head -n 5 | cut -c1-600
  else
    ok "$1: no address and no requested path in the logs"
  fi
}
doctor_is_good() { # all lines ok, but the one a test certificate cannot pass
  op "deploy/vps/wp.sh doctor" > "$work/doctor.txt" 2>&1
  sed 's/^/     /' "$work/doctor.txt"
  grep -q '^ok' "$work/doctor.txt" \
    && ! grep '^FIX' "$work/doctor.txt" | grep -qv 'cannot be reached from here'
}

part "set up as the first boot would"
git config --system --add safe.directory '*'
rm -rf "$origin" "$app"
git clone -q --bare "$src" "$origin" || die "could not make the stand-in for the public repository"
git clone -q --depth 1 "file://$origin" "$app" || die "could not clone it"
chown -R waypoint:waypoint "$app" "$origin"
install -d -o 10001 -g 10001 -m 0700 /var/backups/waypoint
grep -q " $given\$" /etc/hosts || echo "127.0.0.1 $given" >> /etc/hosts
op "deploy/vps/init-env.sh $given" || die "init-env.sh failed"
sed -i "s/$given/$domain/g" "$app/deploy/.env"
# A low limit, so the checks below need few requests.
echo "WAYPOINT_REQUESTS_PER_MINUTE=$limit" >> "$app/deploy/.env"
outside || die "could not make the outside networks"

part "build and start (RUNBOOK step 7)"
start=$(date +%s)
op "deploy/vps/dc.sh up -d --build" > "$work/build.log" 2>&1 || { tail -n 60 "$work/build.log"; die "build or start failed"; }
echo "built and started in $(( $(date +%s) - start )) s"
healthy || { logs | tail -n 30; die "the node did not become healthy"; }
ok "the node is healthy"
fetch_ca || { logs | tail -n 30; die "the web front made no certificate"; }
chmod 644 "$work/root.crt"

part "HTTPS from outside (step 8)"
check "answers over IPv4" answers 4
check "answers over IPv6" answers 6
check "plain HTTP is sent on to HTTPS" \
  test "$(web 1 4 -o /dev/null -w '%{http_code}' "http://$domain/v1/health")" = 308
web 1 4 -D "$work/headers.txt" -o /dev/null "https://$domain/v1/health"
check "one Strict-Transport-Security header" \
  test "$(grep -ci '^strict-transport-security:' "$work/headers.txt")" = 1
check "no Server header" test "$(grep -ci '^server:' "$work/headers.txt")" = 0
doctor_is_good && ok "doctor: every line ok (the certificate line cannot pass here)" || bad "doctor found a problem"

part "nothing but the web is open"
ss -Hltn | awk '{print $4}' | sort -u > "$work/listen.txt"
sed 's/^/     /' "$work/listen.txt"
check "the node and the owner's page listen on this machine only" \
  test "$(grep -E ':(8787|8788)$' "$work/listen.txt" | grep -vc '^127\.0\.0\.1:')" = 0
for to in 10.201.1.1 '[fd00:201:1::1]'; do
  for port in 8787 8788; do
    if ip netns exec wp1 curl -sS --max-time 5 -o /dev/null "http://$to:$port/" 2>/dev/null; then
      bad "port $port is reachable from outside at $to"
    else
      ok "port $port is not reachable from outside at $to"
    fi
  done
done

part "who the limits count"
sleep 61
for fam in 4 6; do
  last=""
  for _ in $(seq 1 "$limit"); do last=$(code 1 "$fam"); done
  check "IPv$fam: $limit requests in a minute are answered" test "$last" = 200
  check "IPv$fam: the next one is refused" test "$(code 1 "$fam")" = 429
  forged=$(code 1 "$fam" -H 'X-Real-IP: 203.0.113.7' -H 'CF-Connecting-IP: 203.0.113.8' \
    -H 'X-Forwarded-For: 203.0.113.9')
  check "IPv$fam: made-up address headers give no fresh allowance" test "$forged" = 429
  other=$(code 2 "$fam")
  check "IPv$fam: another network has its own allowance (got $other)" test "$other" = 200
done

part "the owner's page and invites (step 9)"
op "deploy/vps/wp.sh admin invite 5 14" > "$work/invites.txt" 2>&1
check "invite codes are made" test "$?" = 0
url=$(op "deploy/vps/wp.sh admin url" 2>/dev/null)
case "$url" in
  http://127.0.0.1:8788/*) ok "the owner's page link is for this machine only"
    check "the link opens on this machine" \
      test "$(curl -s -o /dev/null -w '%{http_code}' "$url")" = 200 ;;
  *) bad "the owner's page link does not start with http://127.0.0.1:8788/" ;;
esac

part "what is written down"
sleep 61
web 1 4 -o /dev/null "https://$domain/v1/kit-secret-path" 2>/dev/null
web 1 6 -o /dev/null "https://$domain/v1/kit-secret-path" 2>/dev/null
# Things a stranger on the internet does all day: no name, and plain words sent to the HTTPS port.
ip netns exec wp1 curl -sk --max-time 5 -o /dev/null https://10.201.1.1/kit-secret-path 2>/dev/null
ip netns exec wp1 curl -s --max-time 5 -o /dev/null http://10.201.1.1:443/kit-secret-path 2>/dev/null
logs_are_clean "in ordinary use"
# A phone that gives up half way through sending.
head -c 20000000 /dev/urandom > "$work/big"
chmod 644 "$work/big"
web 1 4 --limit-rate 200k --max-time 3 -X POST --data-binary @"$work/big" -o /dev/null \
  "https://$domain/v1/kit-secret-path" 2>/dev/null
web 1 6 --limit-rate 200k --max-time 3 -X POST --data-binary @"$work/big" -o /dev/null \
  "https://$domain/v1/auth/login/start" -H 'X-Kit: kit-secret-path' 2>/dev/null
sleep 3
logs_are_clean "after sends that were cut off"
op "deploy/vps/dc.sh stop waypoint" > /dev/null 2>&1
down=$(code 1 4)
code 1 6 > /dev/null
web 2 4 -o /dev/null "https://$domain/v1/kit-secret-path" 2>/dev/null
check "with the server stopped the web front says so (got $down)" test "$down" = 502
sleep 2
logs_are_clean "while the server is stopped"
op "deploy/vps/dc.sh start waypoint" > /dev/null 2>&1
healthy || die "the node did not start again"

part "a restart, as after an automatic update"
systemctl restart docker
healthy || bad "the node did not come back by itself"
sleep 61
check "it answers again over IPv4" answers 4
check "it answers again over IPv6" answers 6

part "Google push, once set up, stays in every command"
cp -p "$app/deploy/.env" "$work/env.keep"
echo "COMPOSE_PROFILES=push" >> "$app/deploy/.env"
op "deploy/vps/dc.sh config --services" > "$work/services.txt" 2>/dev/null
check "COMPOSE_PROFILES=push in deploy/.env brings in the relay" grep -qx relay "$work/services.txt"
cp -p "$work/env.keep" "$app/deploy/.env"

part "backup and restore drill (step 10)"
check "the daily backup was made" test -f "/var/backups/waypoint/$(date -u +%F)/waypoint.db"
op "deploy/vps/dc.sh exec -T backup waypoint-server backup /backups/drill" > "$work/backup.log" 2>&1
check "a backup on demand" test -f /var/backups/waypoint/drill/waypoint.db
# Safety copies made before updates are removed once older than the 30 days the policy allows.
recent="/var/backups/waypoint/before-update-$(date -u +%Y%m%d)-0000"
cp -a /var/backups/waypoint/drill /var/backups/waypoint/before-update-20200101-0000
cp -a /var/backups/waypoint/drill "$recent"
op "deploy/vps/dc.sh exec -T backup waypoint-server prune /backups" > "$work/prune.log" 2>&1
check "an old safety copy is removed" test ! -e /var/backups/waypoint/before-update-20200101-0000
check "a new one is kept" test -f "$recent/waypoint.db"
rm -rf "$recent"
key=$(op "deploy/vps/wp.sh node-key" 2>/dev/null)
check "the node has a key" test -n "$key"
(cd "$app" && deploy/vps/restore-drill.sh /var/backups/waypoint/drill "$key") > "$work/drill.log" 2>&1
check "the restore drill passes" test "$?" = 0
sed 's/^/     /' "$work/drill.log"

part "an update (Everyday jobs)"
git clone -q "file://$origin" "$work/dev"
# A change to the web front's settings: it has to take effect, like any other change.
sed -i 's/^\(\t*\)-Server$/\1-Server\n\1X-Kit-Test "2"/' "$work/dev/deploy/Caddyfile"
git -C "$work/dev" -c user.name=kit -c user.email=kit@example.invalid commit -qam "kit test change" \
  || die "the test change did not apply to deploy/Caddyfile"
git -C "$work/dev" push -q origin HEAD:main || die "could not publish the test change"
chown -R waypoint:waypoint "$origin"
new=$(git -C "$work/dev" rev-parse HEAD)
old=$(git -C "$app" rev-parse HEAD)
op "deploy/vps/update.sh --dry-run" > "$work/dry.log" 2>&1
check "a dry run changes nothing" test "$(git -C "$app" rev-parse HEAD)" = "$old"
op "deploy/vps/update.sh" > "$work/update.log" 2>&1
echo "update.sh exit $? (1 is expected here: the certificate line of doctor)"
tail -n 30 "$work/update.log" | sed 's/^/     /'
check "the new code is checked out" test "$(git -C "$app" rev-parse HEAD)" = "$new"
check "the old image was kept" sh -c "docker images --format '{{.Tag}}' waypoint-server | grep -q '^before-update-'"
check "a backup was made first" sh -c "ls /var/backups/waypoint/before-update-*/waypoint.db > /dev/null 2>&1"
healthy || bad "the node is not healthy after the update"
answers 4 || bad "the node does not answer after the update"
web 1 4 -D "$work/headers.txt" -o /dev/null "https://$domain/v1/health"
check "the change to the web front took effect" grep -qi '^x-kit-test: 2' "$work/headers.txt"

part "off-site copies (step 10), to a stand-in for the storage company on this machine"
cat > "$work/store.py" <<'PY'
import http.server, sys
store = {}
class Storage(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def name(self):
        parts = self.path.split('?')[0].strip('/').split('/', 1)
        return parts[1] if len(parts) == 2 and parts[1] else None
    def answer(self, code, body=b''):
        self.send_response(code)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def do_PUT(self):
        store[self.name()] = self.rfile.read(int(self.headers['Content-Length']))
        self.answer(200)
    def do_GET(self):
        name = self.name()
        if name is not None:
            return self.answer(200, store[name]) if name in store else self.answer(404)
        items = ''.join(
            f'<Contents><Key>{k}</Key><LastModified>2026-01-01T00:00:00.000Z</LastModified>'
            f'<ETag>"x"</ETag><Size>{len(v)}</Size><StorageClass>STANDARD</StorageClass></Contents>'
            for k, v in sorted(store.items()))
        self.answer(200, ('<?xml version="1.0" encoding="UTF-8"?>'
            '<ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/"><Name>b</Name>'
            f'<Prefix>waypoint-backup-</Prefix><KeyCount>{len(store)}</KeyCount><MaxKeys>1000</MaxKeys>'
            f'<IsTruncated>false</IsTruncated>{items}</ListBucketResult>').encode())
    def do_DELETE(self):
        store.pop(self.name(), None)
        self.answer(204)
http.server.ThreadingHTTPServer((sys.argv[1], 9000), Storage).serve_forever()
PY
bridge=$(ip -4 -o addr show docker0 | awk '{print $4}' | cut -d/ -f1)
python3 "$work/store.py" "$bridge" > "$work/store.log" 2>&1 &
store_pid=$!
trap 'kill "$store_pid" 2>/dev/null' EXIT
ufw allow from 172.16.0.0/12 to "$bridge" port 9000 proto tcp > /dev/null
offkey=$(op "deploy/vps/wp.sh offsite key" 2>/dev/null)
install -d -o waypoint -g waypoint -m 700 "$app/deploy/secrets"
cat > "$app/deploy/secrets/offsite.env" <<EOF
WAYPOINT_OFFSITE_ENDPOINT=http://$bridge:9000
WAYPOINT_OFFSITE_BUCKET=waypoint-backups
WAYPOINT_OFFSITE_ACCESS_KEY=$(openssl rand -hex 12)
WAYPOINT_OFFSITE_SECRET_KEY=$(openssl rand -hex 24)
WAYPOINT_OFFSITE_KEY=$offkey
EOF
chown waypoint:waypoint "$app/deploy/secrets/offsite.env"
chmod 600 "$app/deploy/secrets/offsite.env"
op "deploy/vps/dc.sh up -d" > "$work/offsite.log" 2>&1
sent=no
for _ in $(seq 1 45); do
  [ -f "/var/backups/waypoint/.offsite-$(date -u +%F)" ] && { sent=yes; break; }
  sleep 2
done
check "the day's copy went off site (got $sent)" test "$sent" = yes
[ "$sent" = yes ] || logs | tail -n 15
op "deploy/vps/wp.sh doctor" > "$work/doctor-offsite.log" 2>&1
check "doctor says when the last copy went off site" grep -q "last good off-site copy" "$work/doctor-offsite.log"

part "restore onto an empty node (RUNBOOK, Restoring)"
# A copy brought by hand belongs to the person who brought it.
rm -rf /home/waypoint/copy
cp -r /var/backups/waypoint/drill /home/waypoint/copy
chown -R waypoint:waypoint /home/waypoint/copy
chmod -R go-rwx /home/waypoint/copy
op "deploy/vps/dc.sh down -v" > "$work/down.log" 2>&1 || die "could not remove the node"
# First the mistake the instructions warn of: the copy as it is, which the server may not read.
op "deploy/vps/dc.sh run --rm -T --no-deps -v /home/waypoint/copy:/restore:ro waypoint restore /restore" \
  > "$work/denied.log" 2>&1
check "a copy the server may not read is refused" test "$?" != 0
check "and it is said to be unreadable, not broken" grep -q 'cannot read /restore' "$work/denied.log"
install -d -o 10001 -g 10001 -m 700 /home/waypoint/restore
cp /home/waypoint/copy/* /home/waypoint/restore/
chown -R 10001:10001 /home/waypoint/restore
op "deploy/vps/dc.sh run --rm -T --no-deps -v /home/waypoint/restore:/restore:ro waypoint restore /restore" \
  > "$work/restore.log" 2>&1
check "the runbook's restore command works" test "$?" = 0
tail -n 6 "$work/restore.log" | sed 's/^/     /'
rm -rf /home/waypoint/restore
op "deploy/vps/dc.sh up -d --build" > "$work/up.log" 2>&1 || bad "the restored node did not start"
healthy || bad "the restored node is not healthy"
check "it is the same server (same node key)" \
  test "$(op "deploy/vps/wp.sh node-key" 2>/dev/null)" = "$key"
doctor_is_good && ok "doctor on the restored node" || bad "doctor found a problem on the restored node"

part "the server is gone: a new one restores from off site (RUNBOOK, Restoring)"
# Nothing of the old server is left but the off-site copy and the settings the owner kept.
op "deploy/vps/dc.sh down -v" > "$work/down.log" 2>&1 || die "could not remove the node"
docker images --format '{{.Repository}}:{{.Tag}}' waypoint-server | xargs -r docker rmi -f > /dev/null
rm -rf /var/backups/waypoint
install -d -o 10001 -g 10001 -m 0700 /var/backups/waypoint
op "deploy/vps/dc.sh build" > "$work/build2.log" 2>&1 || { tail -n 20 "$work/build2.log"; die "build failed"; }
install -d -o 10001 -g 10001 -m 700 /home/waypoint/restore
tool="deploy/vps/dc.sh run --rm -T --no-deps --entrypoint waypoint-server"
name=$(op "$tool backup offsite list" 2> "$work/list.log" | grep 'wpbk$' | tail -n 1)
check "the new server sees the copy (${name:-none})" test -n "$name"
[ -n "$name" ] || tail -n 8 "$work/list.log"
op "$tool -v /home/waypoint/restore:/restore backup offsite fetch $name /restore" > "$work/fetch.log" 2>&1
check "the copy is fetched and opened with the backup key" test "$?" = 0
sed 's/^/     /' "$work/fetch.log" | tail -n 8
op "deploy/vps/dc.sh run --rm -T --no-deps -v /home/waypoint/restore:/restore:ro waypoint restore /restore" \
  > "$work/restore2.log" 2>&1
check "it restores" test "$?" = 0
tail -n 6 "$work/restore2.log" | sed 's/^/     /'
rm -rf /home/waypoint/restore
op "deploy/vps/dc.sh up -d --build" > "$work/up2.log" 2>&1 || bad "the restored node did not start"
healthy || bad "the restored node is not healthy"
check "it is the same server (same node key)" \
  test "$(op "deploy/vps/wp.sh node-key" 2>/dev/null)" = "$key"
doctor_is_good && ok "doctor on the restored node" || bad "doctor found a problem on the restored node"

echo
[ "$failed" = 0 ] && echo "RESULT: the node works." || echo "RESULT: something FAILED (see above)."
rm -rf "$work"
exit "$failed"
