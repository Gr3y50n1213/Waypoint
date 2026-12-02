#!/usr/bin/env bash
# Is the node up, and is its HTTPS certificate being renewed? Run it from ANOTHER machine than the
# node (your other server, or an always-on computer), every five minutes from cron:
#
#   */5 * * * * /opt/waypoint/deploy/vps/uptime-check.sh https://node1.yourdomain.com
#
# It reads only the public health address, so it learns nothing it should not. It prints a line
# and exits 0 when all is well, 1 when not. To be told, set WAYPOINT_ALERT_URL to a notification
# address that takes a plain-text POST (an ntfy topic, for example: pick a long random topic name,
# since anyone who knows the topic can read it). With no alert address it only prints. It tells you
# once when the node has been down for two checks in a row, once when it is back, and once a day
# while the certificate has less than 14 days left (the node renews at 30, so less means it fails).
set -uo pipefail

url=${1:-}
case "$url" in
  https://*|http://127.0.0.1*|http://localhost*) ;;
  *) echo "usage: $0 https://<node address> (http only for a test on this computer)" >&2; exit 2;;
esac
url=${url%/}
alert=${WAYPOINT_ALERT_URL:-}
state_dir=${WAYPOINT_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/waypoint-uptime}
host=$(printf '%s' "$url" | sed -E 's|^https?://||; s|[:/].*$||')
mkdir -p "$state_dir"
key=$(printf '%s' "$host" | tr -c 'a-zA-Z0-9.-' '_')
state="$state_dir/$key"

notify() {
  echo "ALERT: $1"
  if [ -n "$alert" ]; then
    curl -fsS --max-time 15 -d "$1" "$alert" >/dev/null || echo "(the alert could not be sent)" >&2
  fi
}

problem=""
read -r code secs < <(curl -sS --max-time 10 -o "$state_dir/body.$$" -w '%{http_code} %{time_total}\n' \
  "$url/v1/health" 2>/dev/null || echo "000 0")
body=$(cat "$state_dir/body.$$" 2>/dev/null || true); rm -f "$state_dir/body.$$"
if [ "$code" != "200" ] || [ "$body" != "ok" ]; then
  problem="no healthy answer from $host (HTTP $code)"
fi

cert_note=""
if [ -z "$problem" ] && [ "${url#https://}" != "$url" ]; then
  end=$(echo | openssl s_client -connect "$host:443" -servername "$host" 2>/dev/null \
        | openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2)
  if [ -n "$end" ]; then
    days=$(( ( $(date -d "$end" +%s) - $(date +%s) ) / 86400 ))
    cert_note=" certificate ${days}d left"
    if [ "$days" -lt 14 ]; then
      today=$(date -u +%F)
      if [ "$(cat "$state.cert" 2>/dev/null)" != "$today" ]; then
        notify "Waypoint node $host: its certificate has only $days days left; renewal is failing."
        echo "$today" > "$state.cert"
      fi
    fi
  fi
fi

fails=$(cat "$state.fails" 2>/dev/null || echo 0)
if [ -n "$problem" ]; then
  fails=$((fails + 1)); echo "$fails" > "$state.fails"
  echo "DOWN: $problem (check $fails)"
  if [ "$fails" -eq 2 ]; then notify "Waypoint node $host is DOWN: $problem."; fi
  exit 1
fi
if [ "$fails" -ge 2 ]; then notify "Waypoint node $host is back up."; fi
echo 0 > "$state.fails"
echo "ok: $host answered in ${secs}s;${cert_note:- certificate not checked}"
