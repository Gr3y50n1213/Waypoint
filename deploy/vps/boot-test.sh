#!/usr/bin/env bash
# Runs the real first-boot file (cloud-init.yaml) on a THROWAWAY Ubuntu 24.04 machine, the way
# cloud-init would, and checks the result: the user, the SSH and firewall rules, the swap, the
# folders, the code clone, and that the compose files fit together. It is for CI (a runner that
# is thrown away after the job). It changes the firewall, SSH, users and Docker's settings of the
# machine it runs on, so it refuses to run unless told the machine is disposable:
#
#   sudo WAYPOINT_DISPOSABLE_MACHINE=yes deploy/vps/boot-test.sh
#
# Docker's own packages are not installed here (the runner has Docker already); their names are
# checked against the package list instead.
set -euo pipefail

if [ "${WAYPOINT_DISPOSABLE_MACHINE:-}" != yes ]; then
  echo "refusing: this changes the firewall, SSH, users and Docker settings of this machine." >&2
  echo "Run it only on a throwaway machine, with WAYPOINT_DISPOSABLE_MACHINE=yes." >&2
  exit 2
fi
[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 2; }
. /etc/os-release
[ "$ID" = ubuntu ] || { echo "this checks an Ubuntu setup; this machine is $ID" >&2; exit 2; }

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
repo=$(cd "$here/../.." && pwd)
work=$(mktemp -d)
failed=0
ok()  { echo "ok   $*"; }
bad() { echo "FAIL $*"; failed=1; }

export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq python3-yaml openssh-server openssl > /dev/null

# A throwaway public key stands in for the owner's.
ssh-keygen -q -t ed25519 -N '' -f "$work/key"
sed "s|PASTE-YOUR-PUBLIC-KEY-HERE|$(cat "$work/key.pub")|" "$here/cloud-init.yaml" > "$work/user-data.yaml"

# A small stand-in for cloud-init's modules, reading the same file: users, files, packages, then
# the commands. (Package installs skip the two Docker packages: see above.)
python3 - "$work/user-data.yaml" <<'PY'
import os, pwd, subprocess, sys, yaml
cfg = yaml.safe_load(open(sys.argv[1]))
def run(*a):
    print("+", " ".join(a), flush=True)
    subprocess.run(a, check=True)
for u in cfg["users"]:
    try:
        pwd.getpwnam(u["name"])
    except KeyError:
        run("useradd", "-m", "-s", u["shell"], u["name"])
    ssh = f"/home/{u['name']}/.ssh"
    os.makedirs(ssh, exist_ok=True)
    open(f"{ssh}/authorized_keys", "w").write("\n".join(u["ssh_authorized_keys"]) + "\n")
    run("chown", "-R", f"{u['name']}:{u['name']}", ssh)
    run("chmod", "700", ssh)
for f in cfg["write_files"]:
    os.makedirs(os.path.dirname(f["path"]), exist_ok=True)
    open(f["path"], "w").write(f["content"])
    os.chmod(f["path"], int(f["permissions"], 8))
docker = {"docker.io", "docker-compose-v2"}
for p in sorted(docker):
    out = subprocess.run(["apt-cache", "policy", p], capture_output=True, text=True).stdout
    if "Candidate: (none)" in out or "Candidate" not in out:
        sys.exit(f"package {p} has no candidate on this release")
run("apt-get", "install", "-y", "-qq", *[p for p in cfg["packages"] if p not in docker])
for c in cfg["runcmd"]:
    run(*c)
PY

echo "== checks"
[ -f /var/lib/waypoint-first-boot.done ] && ok "the first boot finished" || bad "the first boot did not finish"
id waypoint > /dev/null 2>&1 && ok "the user waypoint exists" || bad "no user waypoint"
id -nG waypoint | tr ' ' '\n' | grep -qx docker && ok "waypoint is in the docker group" || bad "waypoint is not in the docker group"
grep -q "$(cut -d' ' -f2 "$work/key.pub")" /home/waypoint/.ssh/authorized_keys && ok "the key is installed" || bad "the key is missing"
sshd -t && ok "the SSH configuration is valid" || bad "sshd -t failed"
sshd -T 2>/dev/null | grep -qx 'passwordauthentication no' && ok "password sign-in is off" || bad "password sign-in is on"
sshd -T 2>/dev/null | grep -qx 'permitrootlogin no' && ok "root sign-in is off" || bad "root sign-in is on"
status=$(ufw status verbose)
echo "$status" | grep -q 'Default: deny (incoming)' && ok "incoming is denied by default" || bad "incoming is not denied"
echo "$status" | grep -qx 'Logging: off' && ok "the firewall writes down no addresses" || bad "the firewall keeps a log"
for port in 22/tcp 80/tcp 443/tcp 443/udp; do
  echo "$status" | grep -q "^$port .*ALLOW IN" && ok "$port is allowed" || bad "$port is not allowed"
done
[ "$(echo "$status" | grep -c 'ALLOW IN')" -ge 4 ] && [ "$(echo "$status" | grep -E 'ALLOW IN' | grep -vcE '^(22|80|443)(/(tcp|udp))? ')" = 0 ] \
  && ok "nothing else is allowed in" || bad "some other port is open"
swapon --show | grep -q /swapfile && ok "swap is on" || bad "no swap"
[ "$(stat -c '%u' /var/backups/waypoint)" = 10001 ] && [ "$(stat -c '%a' /var/backups/waypoint)" = 700 ] \
  && ok "the backup folder belongs to the server's user, mode 700" || bad "the backup folder has the wrong owner or mode"
[ -d /opt/waypoint/.git ] && ok "the code is cloned" || bad "the code is not cloned"
[ "$(stat -c '%U' /opt/waypoint)" = waypoint ] && ok "the code belongs to waypoint" || bad "the code is owned by someone else"
for svc in fail2ban unattended-upgrades; do
  systemctl is-enabled "$svc" > /dev/null 2>&1 && ok "$svc is enabled" || bad "$svc is not enabled"
done
grep -q 'Automatic-Reboot "true"' /etc/apt/apt.conf.d/52waypoint-upgrades && ok "automatic restarts are set" || bad "automatic restarts are missing"
python3 -c 'import json; json.load(open("/etc/docker/daemon.json"))' && ok "docker's settings are valid JSON" || bad "daemon.json is invalid"

# The settings script and the compose files, as the owner would run them, with this working tree's
# kit in place of the public clone (which may not hold it yet).
rm -rf /opt/waypoint/deploy
cp -r "$repo/deploy" /opt/waypoint/deploy
chown -R waypoint:waypoint /opt/waypoint
if su waypoint -c "cd /opt/waypoint && deploy/vps/init-env.sh cloudflare.com" > "$work/init.log" 2>&1; then ok "init-env.sh wrote deploy/.env"
else bad "init-env.sh failed"; cat "$work/init.log"; fi
[ "$(stat -c '%a' /opt/waypoint/deploy/.env)" = 600 ] && ok "deploy/.env is private (mode 600)" || bad "deploy/.env is not mode 600"
if su waypoint -c "cd /opt/waypoint && deploy/vps/dc.sh config -q" > "$work/config.log" 2>&1; then ok "the compose files fit together"
else bad "docker compose config failed"; cat "$work/config.log"; fi
su waypoint -c "cd /opt/waypoint && deploy/vps/dc.sh config" 2>/dev/null | grep -q 'WAYPOINT_TRUST_CLOUDFLARE: "false"' \
  && ok "the node does not trust Cloudflare's headers on a rented server" || bad "the VPS file did not apply"
touch /opt/waypoint/deploy/secrets/ncmec-password 2>/dev/null || { mkdir -p /opt/waypoint/deploy/secrets && touch /opt/waypoint/deploy/secrets/ncmec-password; }
chown -R waypoint:waypoint /opt/waypoint/deploy/secrets
su waypoint -c "cd /opt/waypoint && deploy/vps/dc.sh config" 2>/dev/null | grep -q 'WAYPOINT_NCMEC_PASSWORD_FILE: /run/secrets/ncmec-password' \
  && ok "the NCMEC login file is added when it exists" || bad "the NCMEC override did not apply"

rm -rf "$work"
exit "$failed"
