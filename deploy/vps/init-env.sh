#!/usr/bin/env bash
# Makes deploy/.env for a node on a rented server from your domain name. Run once, on the server:
#   deploy/vps/init-env.sh <the name people will use, for example node1.yourdomain.com>
# It writes no secret: the server makes its own secrets the first time it starts, and keeps them in
# its data volume (and in every backup). It refuses to overwrite an existing deploy/.env.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
deploy="$here/.."
env_file="$deploy/.env"

if [ $# -ne 1 ]; then echo "usage: $0 <domain name>" >&2; exit 2; fi
domain=$(printf '%s' "$1" | tr 'A-Z' 'a-z')

case "$domain" in
  http*|*/*|*:*|*" "*) echo "Give only the name, like node1.yourdomain.com (no https://, no slash)." >&2; exit 2;;
esac
if ! printf '%s' "$domain" | grep -Eq '^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$'; then
  echo "That does not look like a domain name: $domain" >&2; exit 2
fi
case "$domain" in
  *example.*|*yourdomain*|*your-domain*|*localhost*|*.invalid|*.test|*.local)
    echo "$domain is a placeholder. Use your real domain." >&2; exit 2;;
esac
if [ -e "$env_file" ]; then
  echo "$env_file already exists; not touching it. Edit it by hand if you need to change it." >&2; exit 1
fi

# The name must already point at this server, or the certificate cannot be issued (and a
# certificate authority limits how often you may try).
mapfile -t found < <(getent ahosts "$domain" | awk '{print $1}' | sort -u)
if [ "${#found[@]}" -eq 0 ]; then
  echo "$domain does not resolve yet. Add the DNS record (RUNBOOK.md step 4), wait a few minutes, and run this again." >&2
  exit 1
fi
echo "$domain points to: ${found[*]}"
echo "Check that this matches the address shown by your server provider before you start the node."

umask 077
cp "$deploy/.env.example" "$env_file"
set_key() { # set_key NAME VALUE: replace the line NAME=... (or the commented one), else append
  local name=$1 value=$2
  if grep -Eq "^#? ?${name}=" "$env_file"; then
    sed -i -E "s|^#? ?${name}=.*|${name}=${value}|" "$env_file"
  else
    printf '%s=%s\n' "$name" "$value" >> "$env_file"
  fi
}
set_key WAYPOINT_PUBLIC_URL "https://$domain"
set_key WAYPOINT_DOMAIN "$domain"
set_key WAYPOINT_REGISTRATION invite
set_key WAYPOINT_BACKUP_DIR /var/backups/waypoint
chmod 600 "$env_file"

echo "Wrote $env_file (readable by you only). Registration is by invite code."
echo "Next: start the node (RUNBOOK.md step 7)."
