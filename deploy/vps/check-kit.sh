#!/usr/bin/env bash
# Checks the server kit in this folder without a server: scripts parse, the first-boot file is
# sane and holds no secret, the firewall opens only the three ports, the runbook names only files
# that exist, and the settings script refuses placeholder names. Run from anywhere; CI runs it.
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
cd "$here"
failed=0
ok()  { echo "ok   $*"; }
bad() { echo "FAIL $*"; failed=1; }

for f in *.sh; do
  if bash -n "$f" 2>/dev/null; then ok "$f parses"; else bad "$f has a syntax error"; fi
  if [ -x "$f" ]; then ok "$f is executable"; else bad "$f is not executable (git update-index --chmod=+x)"; fi
done

ci=cloud-init.yaml
head -n 1 "$ci" | grep -qx '#cloud-config' && ok "$ci starts with #cloud-config" || bad "$ci must start with #cloud-config"
[ "$(grep -c '^      - PASTE-YOUR-PUBLIC-KEY-HERE$' "$ci")" = 1 ] \
  && ok "the public-key placeholder is present exactly once" || bad "the public-key placeholder line is missing or repeated"
if grep -Eq 'ssh-(ed25519|rsa|ecdsa)[^ ]* AAAA' "$ci"; then bad "a real public key is written into $ci"; else ok "no real key in $ci"; fi
if grep -vE '^\s*#' "$ci" | grep -Eiq 'secret|token|api[_-]?key|BEGIN [A-Z ]*PRIVATE|chpasswd|(^|[[:space:]])(plain_text_|hashed_)?passwd:'; then
  bad "$ci mentions a secret, token, key block or password"
else ok "no secret-like words in $ci"; fi

ports=$(grep -E '^\s+ufw allow ' "$ci" | sed -E 's/^\s+ufw allow //' | sort | tr '\n' ' ')
[ "$ports" = "22/tcp 443/tcp 443/udp 80/tcp " ] && ok "the firewall opens only 22, 80 and 443" \
  || bad "the firewall rules changed: $ports"
grep -q 'PasswordAuthentication no' "$ci" && grep -q 'PermitRootLogin no' "$ci" \
  && ok "SSH is key-only, no root" || bad "SSH hardening lines are missing"

# The first-boot script, taken out of the YAML (indented six spaces under "content: |").
script=$(mktemp)
awk '/path: \/usr\/local\/sbin\/waypoint-first-boot.sh/{f=1} f&&/content: \|/{g=1;next} g&&/^runcmd:/{exit} g{sub(/^      /,""); print}' "$ci" > "$script"
if [ -s "$script" ] && bash -n "$script" 2>/dev/null; then ok "the embedded first-boot script parses"
else bad "the embedded first-boot script is missing or has a syntax error"; fi
rm -f "$script"

# Every deploy/vps/<name> the runbook mentions must exist.
for name in $(grep -oE 'deploy/vps/[A-Za-z0-9._-]+' RUNBOOK.md | sort -u | sed 's|deploy/vps/||'); do
  [ -e "$name" ] && ok "the runbook's $name exists" || bad "the runbook names deploy/vps/$name, which does not exist"
done

# The settings script must refuse names that are not real.
for name in node.example.org localhost https://x.org foo; do
  out=$(bash ./init-env.sh "$name" 2>&1); code=$?
  if [ "$code" = 2 ]; then ok "init-env.sh refuses '$name'"; else bad "init-env.sh accepted '$name' (exit $code)"; fi
done

exit "$failed"
