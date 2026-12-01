# The collective: design v2 (phase C, 2026-11-13)

How Waypoint's servers work as one collective (`plan-going-public.md` section 3, PLAN.md 6 and
6.1), built on what exists.
- **v1** was reviewed independently: `design-collective-review-2026-11-13.md`. Its claims about
  the code were checked and hold.
- **v2** takes its fixes and its launch simplification.

The owner reads a plain-English summary before anything is built (`plan-to-launch.md`, phase C).

## 1. Goals
- **Nobody belongs to a node.** Any node serves anyone; losing a node loses nothing and nobody
  notices.
- **Global usernames** without a readable list of them.
- **Sign in on any node.**
- **Less metadata than today,** and honest statements about what remains
  (`what-the-server-sees.md` is updated word for word).
- **Built on today's server.** The tables stay as each node's local store, and the signed and
  sealed formats stay.

## 2. Two stages
| | At launch (project nodes only) | Later (outside nodes hold private data) |
|---|---|---|
| Private data | **One cluster:** every project node holds everything, sealed. One primary orders writes; the others receive its write log | **Placement:** each person's, club's and chat's data on R nodes of different operators, chosen from the signed node list |
| Who can see whose data | The project's nodes only, which is the same party as today | Only the R nodes holding it |
| Outside approved nodes before then | Public data, the ledger as **witnesses**, caches and relays. **No private data** | Full nodes |
| Ordering | The primary | A coordinator for each owner, with majority acknowledgements |

The interfaces are shaped for placement from the start: "the replica set" means "all project
nodes" at launch. Moving to placement later is a configuration and repair step, not a rewrite.
Keeping private data off outside nodes until placement exists is the community-safe choice: an
outside operator holding everything would see everyone's metadata.

## 3. Threat model (full entries go into `threat-model.md`)
| Who | Can | Cannot | What stops the rest |
|---|---|---|---|
| A curious node | See what it stores and serves: sizes, timing, the account a request is for | Read sealed data; see the follow graph (section 7) | Sealing; capability reads; padding and batching |
| A bad node | Drop, delay or replay what it holds | Forge, alter, resurrect or un-hide anything (all signed, section 6) | Signatures and signed versions; other copies; phones check |
| A broken-into credential node | **Run offline password guesses against the records it holds** (true of OPAQUE: it stops guessing in advance, not after a break-in) | Get past a strong password quickly | Argon2id stretching, the minimum password strength, passwords used only for new phones and recovery. Said plainly in `what-the-server-sees.md` |
| Fake nodes (Sybil) | Nothing while joining needs approval | — | Approval, expiry, diversity of networks and regions |
| A stolen approval key | Approve nodes until it expires (90 days) or is revoked | Read anything | An offline **root key** pinned in the app issues short-lived approval keys and revocations |
| The ledger primary | Delay entries; try to show two histories | Show two histories unseen | Witnesses never sign two heads of the same size; phones and nodes compare heads |
| A stolen, unlocked phone | Act as that device; try to remove the owner's other devices | Win against the owner's password or recovery key | "Reset by credential" outranks device-signed entries, rotates the identity keys and removes old devices (honest limit: a thief who also knows the password wins) |
| A network watcher | See who talks to which node | See content | Each node's own TLS, no Cloudflare in front |

## 4. Accounts, names and the ledger
- **Account IDs stay as they are** (random, 128-bit). The first ledger entry for an account binds
  its ID to its identity keys, signed. Rotations and renames are later entries with a fresh claim.
  No table is rewritten, and passkey user handles stay valid.
- **The ledger** is an append-only Merkle log of signed account events:
  - name claimed, renamed or released;
  - identity keys rotated;
  - device added or removed;
  - passkey added or removed (planned: today the node keeps passkeys in its own table, which
    needs a fresh sign-in to change and is emptied by a recovery; they join the ledger later);
  - reset by credential;
  - account deleted.

  How it is run:
  - **Sequencer:** the cluster primary.
  - **Witnesses:** the other project nodes, and later approved outside nodes. They check each
    head is consistent and countersign it. A head needs a majority of the fixed witness set, and
    a witness never signs two heads of the same size.
  - **Changing the sequencer** is itself an entry signed by a witness majority, done by hand at
    launch.
  - **Freshness:** heads carry a time. A node without a head fresher than a few minutes refuses
    device sign-ins until it catches up.
  - **Privacy:** entry times are kept to the day, and entries are batched.
- **Key transparency:** phones check that the keys they use for a person match the ledger, and
  pass on the newest head they have seen.
- **Names without a readable list:**
  - Entries carry a VRF label for each name (as in CONIKS), never the name. Only the sequencer
    can make labels, and it proves each lookup.
  - The VRF key is held only by nodes the signed list allows to sequence, and backed up offline.
  - Honest limit: the VRF is classical, so a future quantum attacker with its public key could
    list names.
- **Search** by the start of a username works only over profiles their owners made findable,
  which are public by choice.

## 5. Signing in on any node
- **Device keys (new).** Each phone makes its own signing key when it is added. It goes into the
  ledger, signed by the identity key, the new device, and one of these:
  - an existing device;
  - the credential node, right after a password or passkey sign-in on the new phone, or after
    an older phone approved it by QR code (added 2026-11-13). The password already opens the
    key bundle and can reset the account, so this gives it nothing it did not have; a QR
    approval needs a fresh password or passkey sign-in on the older phone. The identity key
    must still sign, so a stolen session alone cannot add a device. A reset needs the password
    or a passkey itself.

  How device keys are used:
  - Sign-in is a challenge signed with the device key, checked against the ledger. The
    signature names the node, so one node cannot pass it on to another. It gives a session on
    that node only.
  - Removing a device ends its sessions on every node. Sessions that no device is known for
    (older sign-ins) end too, other than the one making the change.
  - A device key proves the phone, not the person: whoever holds the unlocked phone can use
    it. So a session made with one cannot change the password, approve or add a device, take
    out another device, delete the account, or get the credential node's co-signature. Those
    keep asking for the password or a passkey. A phone may still take itself out (signing out).
  - **Changing the password or recovering the account** stops every other device signing in
    with its key, as it signs out their sessions today (added 2026-11-13). Otherwise a phone
    someone added with a stolen password would sign straight back in. Each device signs in once
    with the new password and proves its key, then may use it again.
- **Deleting an account** needs a fresh password or passkey sign-in, as today. The node then
  writes the Delete entry itself and signs it. A Delete entry sent by a phone is refused, so
  an unlocked phone alone cannot end an account.
- **Reset by credential.** After a successful password or recovery-key sign-in, the credential
  node co-signs a reset entry. That rotates the identity keys and removes every older device.
  The phone then re-wraps follower and club keys (a key epoch, as today).
- **Passwords (OPAQUE)** are for new phones and recovery only. The cluster keeps one OPAQUE setup,
  as today; the cluster is one party, so per-node setups would add nothing.
  - **Later, when outside credential nodes exist:** a separate registration with each, and a
    signed **credential generation** in the ledger, so a node with an older record refuses it.
    Each registration seals its own copy of the key bundle.
  - Guessing limits are shared through the ledger, or the budget multiplies.
- **Passkeys:**
  - one address for the collective (`id.<domain>`), set separately from each node's address;
  - a flow starts and finishes on one node, since challenges are held in memory;
  - the per-node signature counter is dropped (synced passkeys report 0 anyway);
  - the PRF-sealed bundle is kept with the credential records.

## 6. Everything signed, so no node can replay, resurrect or un-hide
- **Signed headers on backups:** each blob carries a per-item counter, signed with the device key.
  Today the server assigns the version (`blobs.seq`); a node could then serve an old version as
  current.
- **Signed edits and tombstones** for every kind, public and private: posts, comments, messages,
  routes, segments, efforts, challenges, events.
- **Owner signatures on segments, public routes and challenges.** Today they have none
  (`db.rs`), and they must have one before any node copies them.
- **Hides are signed moderation verdicts,** never a plain flag.
- Phones and nodes refuse anything unsigned, older than what they have seen, or deleted.

## 7. Less metadata: a decision for every table
Done table by table at the start of building (D0). The principles:
- **Follows are sealed.** Access checks use **capability tokens**: from each follower key epoch,
  `HKDF(follower key, "feed token")`. The owner stores only its hash with their post list, and
  any node checks a token without learning who presented it. So reading the feed reveals no
  follow.
- **The follower key envelopes** (`group_keys.member_id`) are addressed by a per-scope derived key,
  not the follower's account.
- **Notifications** across nodes say only "something for account Y". The detail is sealed to Y.
- **Kept on project moderation nodes only, never copied:** email addresses (`account_email`) and
  revealed reports (`reports.revealed`).
- **Accepted leaks at launch,** stated plainly: membership of clubs and chats (the cluster needs
  it to deliver), push endpoints, who cheers or comments on what (the target's nodes).
- **Media** is stored in R2 through the nodes and padded to size steps, as backups already are.

## 8. The node list
- **A node record** holds the node's key, address, operator, region and network, the disk and
  bandwidth it offers, its protocol version and its own signature. The **approval signature** is
  made with a short-lived approval key, issued by the **root key** that the app pins.
- **List versions** are numbered and expire after a few days. The app refuses an expired list and
  fetches it from at least two seed nodes.
- **Placement** (later) is a pure function of the signed list. Health only decides which node to
  talk to first. Capacity changes are signed list updates.
- **Diversity:** at most one copy per operator, then per network and region. Operators are vetted
  by hand with a real contact.

## 9. The cluster at launch
- **One primary** takes writes, in order; the others receive its write log and serve reads. Any
  node forwards a write to the primary.
- **A write counts once a majority of nodes has it.** With two nodes that means both, so if one is
  down, writes pause: phones queue them, nothing is lost, and reads go on.
- **The primary is also the ledger sequencer.** Changing the primary is the same signed, by-hand
  step as changing the sequencer.
- **Chats and clubs** order by `(primary term, seq)`. The message ID is the identity of a message,
  so anything doubled in a hand-over is merged by `(created time, message ID)`.

## 10. Later (after launch): placement, coordinators, repair
- Each owner's data goes on R = 3 nodes of different operators.
- A coordinator orders writes, and a write counts with **signed acknowledgements from a
  majority**, given in order and seen by the phone.
- Repair works from signed inventories that the phone can also check, and audits use
  nonce-challenged byte ranges (PLAN.md 6.1). Allowance tallies are carried by the phone, so a
  bad coordinator cannot freeze anyone's uploads.

## 11. Moving from today's single server
1. Today's server becomes the cluster primary.
2. The ledger starts with each account's ID, keys, name label and devices; each phone signs its
   first entries on its next sign-in.
3. Backups gain signed headers as each item is next written. Older items are read as they are
   until then.
4. Segments, routes and challenges without signatures stay readable, marked "made before
   signatures". New ones must be signed.

## 12. Building and testing (plan-to-launch phase D)
| Step | What |
|---|---|
| D0 | The table-by-table metadata decisions (`collective-d0-tables.md`); `what-the-server-sees.md` follows as each change ships |
| D1 | Root key and node list; device keys; the ledger with VRF labels and witnesses; signing in anywhere; reset by credential |
| D2 | Signed headers, edits and tombstones; owner signatures on public items; verdicts |
| D3 | The cluster: write log, forwarding, majority writes, hand-over by hand |
| D4 | Capability feed reads, sealed follows and notifications, media in R2 |
| D5 | The app: node list, sign-in anywhere, checking signatures and heads |
| D6 | Tests on several nodes on this PC |

D6 runs every attack as a test: kill a node mid-write; partition; replay an old version; forge;
resurrect a deleted item; un-hide; equivocate; use a revoked device or node; use an expired
list; a stolen phone racing its owner.
