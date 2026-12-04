# Run a Waypoint storage node

A storage node keeps locked parts of a Waypoint server's backup, so that if the server is lost it
can be got back. It runs on a spare computer. You need no domain name, no open port and no
certificate: the node only calls out to the server.

**Status:** new and not yet tried with real volunteers. The server has to switch the pool on, and
its owner approves each node before it holds anything.

## What you need
- A computer that is on most of the time, with at least 20 GB of free disk to give (Linux, or
  Windows or macOS with Docker). A home connection is fine.
- Docker with Compose.
- The server's address, from its owner.

## Set it up
1. Get the code: `git clone https://github.com/Gr3y50n1213/Waypoint && cd Waypoint`
2. `cp deploy/storage/node.env.example deploy/storage/node.env` and fill in the three lines.
3. Start it: `docker compose -f deploy/storage/docker-compose.yml up -d --build` (the first build
   takes a while).
4. Print your node's id:
   `docker compose -f deploy/storage/docker-compose.yml run --rm storage storage id`
5. Send the server's owner that id (and the name you put in `node.env`). They approve it. Until
   then the node waits and holds nothing; a request left undecided for a week is forgotten (a
   running node simply asks again).

The name in `node.env` says who runs the node: letters, digits, spaces and `- _ . '` only, at most
80 characters. One person running several nodes should use the same name on all of them, so that
two copies of one part never sit with them. One home address can bring at most five new nodes an
hour.

## On Windows, without Docker
The server's owner (or you, with Rust installed) makes a folder with
`deploy/storage/windows/make-kit.sh <folder>`: the program, two double-click files, a guide
(`README.txt`) and the licences. Copy the folder to the Windows computer and follow the guide.
No installation and no open ports. One difference from Docker: on Windows the node does not
watch how full the disk is, so offer only room you can spare.
`deploy/storage/windows/rehearsal.sh <kit>` loses a throwaway server on one computer and gets
it back through the kit. A node approved while it waits gets its first pieces within about five
minutes.

## What your computer holds
Files named by random ids. Each is a locked part of the server's backup that you cannot open; the
only readable words in it say when that copy was made and which part this is. You can also see the sizes,
when parts arrive, are checked and are deleted, and the server's address. The node obeys only
orders signed by the server it joined, and deletes a file only when ordered to.

If the server is lost, its owner sets up a new one at the same address, and your node sends it the
parts it asks for, still locked. It will do nothing else for it.

## What you are agreeing to
- You are doing a favour: there is no pay and no promise either way. Stop whenever you like.
- Do not try to open, change or pass on the pieces.
- When you stop for good, delete the data (the Docker volume, or the kit's folder on Windows).
- If the server's owner asks you to delete it, do.

## Looking after it
- Logs: `docker compose -f deploy/storage/docker-compose.yml logs storage` (errors and its id).
- Update: `git pull`, then step 3 again.
- Its key and the parts are in the Docker volume `storage_pool-data`. Deleting the volume makes it
  a new node (new id, to be approved again).
- **Leaving:** just stop it (`docker compose ... down`). The server notices after a week without a
  word and places its parts elsewhere.
- **If the server disappears,** please keep your node running (or at least keep the volume): it may
  be one of the only ways to get that server back.

# For the person running the server

## Switch it on
The pool uses the same backup key as off-site copies (`docs/host-guide.md`, "Off-site backups").
1. If you have no key yet: `docker compose -f deploy/docker-compose.yml run --rm waypoint offsite key`.
   **Write it down and keep it away from the server.** Without it nothing can be got back.
2. In `deploy/.env`: `WAYPOINT_POOL=on` and `WAYPOINT_OFFSITE_KEY=<the key>`. (Not with a cluster
   yet.) The S3 settings are not needed.
3. Restart the server.

Once a day the server makes a locked copy of everything and shares it out. A copy is complete when
every part is on at least one node; up to three people hold each part; the newest three complete
copies are kept. The copy is held in memory while it is made, and the 2 GiB limit of off-site
copies applies. If making one fails, the server says why in its log and tries again in an hour.

**If you change the backup key,** keep the old one until `doctor` shows a complete copy again:
until then the only copies on the nodes are locked with the old key.

Think before switching it on for other people's data: it puts locked copies on other people's
computers, which your privacy notice has to say.

## Day to day
- `waypoint-server pool list` shows the copies and the nodes waiting, approved and blocked.
- `waypoint-server pool approve <id> [name]`. Give the name as you know the person: it is the one
  that counts when parts are placed.
- `waypoint-server pool block <id>`: its parts stop counting at once, are placed elsewhere, and it
  is told to delete what it has. `pool forget <id>` then removes it from the list.
- `waypoint-server doctor` says how many complete copies there are and how new the newest is, and
  warns when the pool is off while approved nodes are still in it.

A node loses a part (and it is placed again) when it fails a check, asks for it more than three
times, leaves a check unanswered three times, has not fetched and passed the first check within two
days, or has been silent for a week. The server only gives up on a node this way after it has itself
been running for an hour, so switching it off for a holiday does not cost you your copies.

## The server is lost: get it back
You need: the backup key, and the same address (domain) pointing at the new computer.
1. Install Waypoint on the new computer, but **do not start it**. Put `WAYPOINT_OFFSITE_KEY` and
   `WAYPOINT_POOL=on` in `deploy/.env` (without the second, no new copies are made after the
   recovery), and set up the same tunnel or front proxy as before.
2. Collect the backup from the nodes (this takes at least 15 minutes, while they find the new
   computer):
   `docker compose -f deploy/docker-compose.yml run --rm --service-ports waypoint pool recover /data/recovered`
   If a copy turns out to be damaged it says so and goes on to an older one. If you have to stop
   it, run the same command again: it keeps what it already has.
3. When it says it has recovered a copy (it says when that copy was made):
   `docker compose -f deploy/docker-compose.yml run --rm waypoint restore /data/recovered`
4. Start the server (`up -d`). Check it, then run `waypoint-server pool resume` (it lists the nodes
   first). Until you do, nothing new is placed or deleted.
5. Delete the folder with the opened backup, which holds the server's secrets:
   `docker compose -f deploy/docker-compose.yml run --rm --entrypoint rm waypoint -rf /data/recovered`

**What you get back** is the server as it was when that copy was made: usually less than a day before
it was lost if copies were being made and nodes were online, older if not (`doctor` shows the
newest complete copy, so look at it now and then). Changes after that are gone from the server;
people's phones still have their own activities.

A node that joined, or was approved, after that copy was made is waiting again after the recovery
(`pool list` shows it): approve it as before. This is usual in a pool only a day old.

## After restoring an ordinary backup
No orders at all go out until `waypoint-server pool resume`. Run `pool list` first: a node blocked
after that backup was made shows as approved again, so block it again before resuming.
