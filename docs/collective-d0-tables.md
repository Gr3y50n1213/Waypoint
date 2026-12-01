# Collective D0: what each table becomes (2026-11-13)

Step D0 of `plan-to-launch.md` phase D: one decision for every server table, made before any
building. It follows `design-collective.md` v2, section 7.

Each table gets one of four outcomes:
- **Public:** anyone may see it, so outside approved nodes may hold and cache it.
- **Sealed:** the server holds it locked and cannot read it.
- **Phone only:** it leaves the server and lives in the owner's sealed backup.
- **Stated leak:** the project's nodes still see it in plain, because they need it to deliver
  or to keep people safe. Each one is written word for word into `what-the-server-sees.md`
  **when the change ships**, not before. That page always describes what is true today.

## Who sees what at launch
| | Sees |
|---|---|
| Project nodes (the cluster) | Everything below, sealed or plain as the table says. The same party as today. |
| Outside approved nodes | Only rows marked **Public**, plus the ledger (name labels, never names). |
| Moderation copies | Email addresses and revealed reports: only on project nodes the signed node list marks as moderation nodes. Outside nodes never. |

## Accounts and sign-in
| Table | Decision | What changes | Package |
|---|---|---|---|
| `accounts` | Stated leak: the project's nodes keep the username list, as today | Password records stay on project nodes only. The **ledger** (which outside witnesses see) carries VRF name labels, never names. Removing the plain username column is later work, and the page says so. | D1 |
| `sessions` | Stays on the node that made it | Sign-in on any node with a device key; sessions are per node. Removing a device ends its sessions everywhere (from the ledger). `device_trust` (beside it, per node) lists which devices may sign in with their key: a password change or recovery empties it but for the caller's device. No times. | D1 |
| `identities` | Public (keys), moved into the ledger | The first ledger entry binds the random account ID to the keys. The sealed key bundle stays with the password records. | D1 |
| `passkeys` | Stays on project nodes | One passkey address for the collective; signature counter dropped; the PRF-sealed bundle stays. | D1 |
| `account_email` | Moderation copies only | Never copied to outside nodes. | D3 |
| `invites` | Stays on project nodes | No change. | — |

## Your backup
| Table | Decision | What changes | Package |
|---|---|---|---|
| `blobs` | Sealed (as today); kind, size and time are a stated leak | **Built 2026-11-13 (D2.1), signed with the identity key (plan-d2.md says why):** each item gets a signed header and a per-item counter, so no node can serve an old version as new. Deleting leaves a signed tombstone. | D2 |

## Profiles and the follow graph
| Table | Decision | What changes | Package |
|---|---|---|---|
| `profiles` | Public when the profile is public; otherwise sealed | A private profile's photo and cover are sealed under the followers key, as its bio already is to your own devices. Display name stays public (it is how people find you). | D4 |
| `follows` | **Phone only** | Each phone keeps who it follows and who follows it in its sealed backup. The server keeps no follow table. Counts on a profile are the owner's own, signed. | D4 |
| `group_keys` (followers scope) | Sealed, under a mailbox ID | When a follow is accepted, the two phones agree a random **mailbox ID**. New follower keys are left under it, so the server sees how many followers you have but not who. | D4 |
| `group_keys` (club and chat scopes) | Stated leak (membership) | As today: the cluster needs membership to deliver. | — |
| `group_scopes` | Stated leak | Epoch numbers only. | — |
| `mutes` | **Phone only** | Muting is only about your own Feed, so your phone does it. **Done 2026-11-13 (D4.1):** the server's table and endpoints are gone (no app ever used them); a mute button on the phone is a later feature. | D4 |
| `blocks` | Stated leak | The server must stop a blocked person commenting, messaging or reaching you, so it has to know. Said plainly. | — |

**Reading the Feed without revealing follows.** Your phone asks for each person's new posts with a
**capability token** (`HKDF(follower key, "feed token")`), on a connection that carries no
session. The node checks the token against the hash the owner stored, so it learns that *someone*
with the key read, never who. Honest limit, stated on the page: a node that wanted to could try to
match those reads to your signed-in requests by your IP address and timing. Mitigations: the
phone fetches in batches, mixes in reads of people it does not follow, and reuses no connection.
A VPN or Tor removes the address.

**Follow requests.** Asking to follow someone is a sealed message to them, so the server sees that
you sent *something* to that person (it must, to stop spam and enforce blocks), not that it was a
follow request, nor whether it was accepted.

## Posts, comments, cheers, media
| Table | Decision | What changes | Package |
|---|---|---|---|
| `posts` | Public posts public; others sealed (as today). Owner, audience and time are a stated leak | Signed edits and tombstones (**built 2026-11-13, D2.3**: version stamps and signed deletions, `item_versions`); `hidden` becomes a signed moderation verdict (**built 2026-11-13, D2.4**: `verdicts`). | D2 |
| `comments`, `cheers` | Stated leak (who reacted to what) | Signed edits and tombstones for comments (**built 2026-11-13, D2.3**). | D2 |
| `media` | Sealed (as today) | Stored in R2 through the nodes, padded to size steps like backups. | D4 |
| `notifications` | **Sealed** | A row holds only the recipient, the time and a sealed body made by the acting phone (or the node, for moderation notices). No kind, actor or target in plain. | D4 |
| `push_targets` | Stated leak | Push addresses stay on the project nodes that send pushes. Wake-ups carry nothing, as today. | — |

## Clubs, events, chats
| Table | Decision | What changes | Package |
|---|---|---|---|
| `clubs` | Public clubs public; a private club's name and description sealed (as today) | Hide becomes a signed verdict (**built 2026-11-13, D2.4**). | D2 |
| `club_members` | Stated leak | The cluster needs membership to deliver. | — |
| `events` | Public events public; others sealed (as today); times a stated leak | Signed edits and tombstones. | D2 |
| `rsvps` | Stated leak (who answered) | A later candidate for sealing the answer itself. | — |
| `conversations`, `conv_members`, `messages` | Content sealed (as today); members, senders, times and read positions a stated leak | Messages ordered by (primary term, seq) and merged by (created time, message ID) after a hand-over. Starting a chat with someone who does not follow you becomes a **message request** they accept; your phone accepts requests from people you follow by itself, since the server no longer knows who that is. | D3, D4 |

## Live sharing
| Table | Decision | What changes | Package |
|---|---|---|---|
| `live_shares`, `live_updates` | Sealed updates (as today); that a share is running is a stated leak | No change. | — |
| `live_viewers` | **Sealed**, under mailbox IDs | The owner's phone picks viewers from people it follows both ways and leaves envelopes under their mailbox IDs. Blocking or unfollowing a viewer removes them from the owner's phone at once, and the share ends at its time limit as today. | D4 |

## Public things (outside nodes may hold these)
| Table | Decision | What changes | Package |
|---|---|---|---|
| `segments`, `public_routes` | Public | Owner signatures on new ones (**built 2026-11-13, D2.2**: checked and shown; required once every app signs); older ones marked "made before signatures". | D2 |
| `efforts`, `effort_flags` | Public (efforts are signed already); flags stay on project nodes | Signed tombstones (**built 2026-11-13, D2.3**). | D2 |
| `challenges`, `challenge_entries` | Public challenges public; a private club's titles sealed (as today) | Owner signatures on new challenges (**built 2026-11-13, D2.2**). | D2 |

## Safety
| Table | Decision | What changes | Package |
|---|---|---|---|
| `reports` | Project nodes; `revealed` on moderation copies only | Verdicts are signed (**built 2026-11-13, D2.4**). | D2, D3 |

## What gets better, in plain words
At launch the project's nodes stop knowing **who follows whom**, **who you mute**, **who can watch
your live share**, and **what your notifications are about**. Outside nodes see only what is
public and name labels. Everything else on this page is said plainly in `what-the-server-sees.md`
as each change ships.
