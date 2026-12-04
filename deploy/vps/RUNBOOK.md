# Running a Waypoint node on a rented server: a first-timer's runbook

For someone who has never set up a server. Every step says what to type and what you should see.
Plan on about an hour of your own time, plus a wait of 20 to 40 minutes while the server builds the
program. Nothing here costs more than the server's monthly price and the domain.

**Honest status:** the first-boot file has been run for real on a throwaway Ubuntu 24.04 machine in
the cloud (2026-12-02): the user, key-only SSH, the firewall with three ports, swap, the folders,
the code download, the settings script and the way the compose files fit together all checked out
(`deploy/vps/boot-test.sh`). The restore drill, the settings script, the update script's backup
step and the uptime check were tested on a home computer against a real backup. **Not yet tested:**
building and starting the node on a rented server, getting its HTTPS certificate, and any one
provider's own web pages, so expect to meet one or two small surprises there. If a step does not look like what is described, stop and read
"When something is wrong" at the end before trying anything else.

## What you need first
1. **A domain name** you control (for example `yourdomain.com`), with its DNS managed somewhere you
   can add records (Cloudflare is fine).
2. **An account at a server provider** that offers Ubuntu 24.04 and a "cloud-init" or "user data"
   box when you create a server (Hetzner, DigitalOcean, Vultr and others do). A card, or whatever
   they take.
3. **A server size** of at least 2 CPU cores, 4 GB memory and 80 GB disk. Prices change often; read
   the provider's own price page on the day you buy.
4. **An SSH key** on your own computer (step 1). It is how you sign in; there is no password.

One server is enough to start. Add the others later (step 12); do not rush it.

## Step 1: make your SSH key (on your own computer, once)
In PowerShell:
```
ssh-keygen -t ed25519 -C "waypoint-node"
```
Press Enter for the default place. A passphrase is a good idea (it protects the key file if your
computer is stolen). Then show the **public** half:
```
Get-Content $env:USERPROFILE\.ssh\id_ed25519.pub
```
It is one line starting with `ssh-ed25519`. That line is safe to paste anywhere. The other file,
without `.pub`, is **private**: never paste it, send it, or put it in a repository. Back it up with
your other secrets (a password manager, and a USB stick kept somewhere else).

## Step 2: prepare the first-boot file
Open `deploy/vps/cloud-init.yaml` in Notepad. Find the line

```
      - PASTE-YOUR-PUBLIC-KEY-HERE
```
and replace `PASTE-YOUR-PUBLIC-KEY-HERE` with your public key line from step 1. Change nothing
else. (For a second server, also change the restart time `04:30` to another time, such as
`05:30`.) The file holds no secret.

## Step 3: create the server
In the provider's website: create a server, choose **Ubuntu 24.04**, the size from above, a
location, and **no password** (choose your key or none; the file installs the key). Open the
"cloud-init", "user data" or "startup script" section and paste the **whole file**. Create it.
Write down the server's **IPv4 address** (and IPv6 if it has one). Wait about five minutes: the
server is installing and updating itself, then it sets up the firewall.

## Step 4: point your domain name at it
In your DNS (Cloudflare: your domain, DNS, Records, Add record):
- Type `A`, Name `node1` (so the address will be `node1.yourdomain.com`), IPv4 address: the
  server's. **Proxy status: "DNS only" (grey cloud).** If the cloud is orange, traffic would go
  through a company in the middle, which defeats the point of this setup.
- If the server has an IPv6 address, add the same with type `AAAA`.

## Step 5: sign in and check the first boot
```
ssh waypoint@node1.yourdomain.com
```
The first time it asks whether to trust the server: type `yes`. Then:
```
cat /var/lib/waypoint-first-boot.done
sudo ufw status
```
The first command succeeds silently if the file exists (it prints nothing, or an error if it is
missing). The second should list ports 22, 80 and 443 allowed and nothing else. If the file is
missing, the first boot is still running or stopped: `sudo tail -n 40 /var/log/waypoint-first-boot.log`
says which. If it says **STOPPED: no valid public key**, you pasted the key wrongly: delete the
server and redo steps 2 and 3.

If you cannot sign in at all, use the provider's web console to look at that log. Do not turn
password sign-in on to get around it.

## Step 6: make the settings
```
cd /opt/waypoint
deploy/vps/init-env.sh node1.yourdomain.com
```
It checks the name points somewhere, shows the address it points to (compare it with the one on
the provider's page), and writes `deploy/.env` with the public address, invite-only sign-up and the
backup folder. It contains no secrets; the server makes its own on first start.

## Step 7: start the node
The first build takes 15 to 40 minutes. Run it inside `tmux` so it survives a dropped connection:
```
tmux new -s build
deploy/vps/dc.sh up -d --build
```
Detach with `Ctrl+b` then `d`; come back with `tmux attach -t build`. When the command returns to
the prompt, it is up.

## Step 8: check it
```
deploy/vps/wp.sh doctor
```
Every line should start with `ok`. Then open `https://node1.yourdomain.com/v1/health` in a browser:
it should show `ok` with a lock icon. The certificate is fetched by itself within a minute of the
first start.
- No certificate or a lock warning: `deploy/vps/dc.sh logs caddy`. The usual causes: the DNS record
  is wrong or orange, or ports 80 and 443 are closed (check the provider's own firewall too).
- A "FIX" line from doctor: it says what is wrong in plain words.

## Step 9: invite codes and the owner's page
```
deploy/vps/wp.sh admin invite 5 14
```
makes five codes valid for 14 days (new accounts need one). The owner's page for reports and
suspensions never faces the internet. To open it, on your own computer:
```
ssh -L 8788:127.0.0.1:8788 waypoint@node1.yourdomain.com
```
leave that window open, run `deploy/vps/wp.sh admin url` in a second sign-in, and open the link it
prints (it starts with `http://127.0.0.1:8788/`) in your own browser. The link holds a secret: do
not paste it anywhere.

## Step 10: backups, and proving they work
The node copies its database and secrets to `/var/backups/waypoint` every day and keeps 14. That is
on the same server, so **it does not protect you if the server is lost**. Do both of these this
week:
1. **Off-site copies:** set up the locked daily copy to cloud storage (`docs/host-guide.md`,
   "Off-site backups"). Write down the backup key somewhere that is not this server. Without it the
   copies cannot be opened.
2. **The restore drill** (needs the folder's owner, so with `sudo`):
   ```
   cd /opt/waypoint
   sudo deploy/vps/restore-drill.sh /var/backups/waypoint/<the newest day> "$(deploy/vps/wp.sh node-key)"
   ```
   It restores the backup into a throwaway copy, starts it, checks it and compares its key with
   the live node's, then deletes the copy. The last line must read **RESULT: the backup restores into
   a working server.** Repeat it monthly, and after any change to how backups work. A drill that fails
   means the backups cannot be trusted: tell your agent before doing anything else.

## Step 11: know when it is down
From **another** machine (your second server later, or an always-on computer), run every five
minutes. On Linux, `crontab -e` and add:
```
*/5 * * * * WAYPOINT_ALERT_URL=https://ntfy.sh/<a-long-random-topic> /opt/waypoint/deploy/vps/uptime-check.sh https://node1.yourdomain.com
```
It sends a phone notification (install the free ntfy app and subscribe to your topic) when the
node has been down for two checks, when it is back, and when its certificate is not renewing.
Choose a long random topic name: anyone who knows the topic can read it. Until you have a second
machine, a free outside monitoring service pointed at `https://node1.yourdomain.com/v1/health` does
the same job; it only ever sees that address.

## Step 12: later, more nodes
**Not yet.** Today the app knows one server address and trusts that one server's key, so a second
node cannot take over for phones: it would only be a live copy of the data. Joined as a group it
also makes things worse: a write needs most of the nodes, so **with two, both must be up** (with
three, any two). Set up a group only once the app can use more than one node
(`docs/ROADMAP.md`, federation). Until then one server with off-site backups is the better setup.
The steps for a group, for testing, are in `docs/host-guide.md`, "Several nodes as one cluster".
Do the restore drill on the first node before trying it.

## Everyday jobs
| Job | Command (from `/opt/waypoint`) |
|---|---|
| Is it healthy? | `deploy/vps/wp.sh doctor` |
| Counts (no names) | `deploy/vps/wp.sh stats` |
| New invite codes | `deploy/vps/wp.sh admin invite 5 14` |
| Update to the newest code | `deploy/vps/update.sh` (first `deploy/vps/update.sh --dry-run` to see the steps) |
| Look at what is running | `deploy/vps/dc.sh ps` |
| Errors only (no requests are logged) | `deploy/vps/dc.sh logs waypoint` |

`update.sh` makes a backup, keeps the old program, rebuilds, restarts and runs the check. If the
check fails it prints how to go back.

## Restoring on a new server (the server is lost)
1. Do steps 1 to 6 on a new server (the same domain name can point to it once the old one is gone).
   Then build the program **without starting it**, and make an empty folder for the backup that the
   server's own user can use:
   ```
   cd /opt/waypoint
   deploy/vps/dc.sh build
   sudo install -d -o 10001 -g 10001 -m 700 /home/waypoint/restore
   ```
2. Put the newest backup in that folder, one of two ways.
   - **From off-site storage:** make `deploy/secrets/offsite.env` again (same bucket, and the
     **backup key** you wrote down), then:
     ```
     tool="deploy/vps/dc.sh run --rm --no-deps --entrypoint waypoint-server"
     $tool backup offsite list
     $tool -v /home/waypoint/restore:/restore backup offsite fetch <the newest name> /restore
     ```
   - **From a copy you kept:** copy it to the server, then
     ```
     sudo cp <the folder you copied>/* /home/waypoint/restore/
     sudo chown -R 10001:10001 /home/waypoint/restore
     ```
3. Put it in the data volume **before** the first start, then start and check:
   ```
   deploy/vps/dc.sh run --rm --no-deps -v /home/waypoint/restore:/restore:ro waypoint restore /restore
   deploy/vps/dc.sh up -d --build
   deploy/vps/wp.sh doctor
   ```
4. Delete the folder, which holds the server's secrets: `sudo rm -rf /home/waypoint/restore`.
5. Tell members they will be asked to sign in again: a restore ends every sign-in, because the
   backup also holds sign-ins that have ended since it was made.

The server keeps its own key and everyone's logins, because both come from the backup. Accounts
deleted after the backup was made are deleted again at that first start, as far as the backup knows
of them (the backup service notes them every hour; an off-site copy knows what was known when it
was sent).

## When something is wrong
- **The app gets errors but `doctor` is fine:** the web front keeps no line about failed requests
  (it would hold visitors' addresses). To look into it, remove the `log` block in
  `deploy/Caddyfile`, run `deploy/vps/dc.sh up -d --force-recreate caddy`, then
  `deploy/vps/dc.sh logs caddy`. Afterwards undo it: `git checkout deploy/Caddyfile`, then the
  same recreate command, which also throws away the lines written meanwhile.
- **A step does not look right:** stop, copy the exact output, and ask. Guessing on a server that
  holds other people's accounts costs more than a question.
- **Locked out of SSH:** use the provider's web console; do not enable passwords. Check
  `sudo journalctl -u ssh -n 30`.
- **The build ran out of memory or disk:** the first-boot file adds 2 GB of swap; with less than
  4 GB of memory, pick a bigger size. `df -h` shows disk space.
- **Never** copy `deploy/.env`, the data volume or a backup into a chat, an issue or the repository.
  Backups hold the file without which nobody can log in.
- **The domain is the address phones use.** Changing it later means every phone must be told the
  new address, so choose it once and keep it.

## What this setup does and does not do
- Does: key-only sign-in, a firewall with three ports, automatic security updates, a node with
  its own HTTPS and no company in front, daily backups, a way to prove them, a health check.
  Neither the web front nor the firewall writes down who visits.
- Does not: protect against someone with the provider's account (use two-factor sign-in there), watch
  the logs for you (the node writes none of the requests, by design), or replace a legal review of
  who runs the service (`docs/ROADMAP.md`, section B).
