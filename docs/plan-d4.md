# Phase D4: less for any server to see (plan, 2026-11-13)

Design: `docs/design-collective.md` section 7; tables: `docs/collective-d0-tables.md` (rows
marked D4). Goal: a curious or broken-into node learns as little as possible about who follows,
mutes or talks to whom. Built on branch `phase-d`, one package at a time, smallest and most
contained first, each with its tests, docs and audit entry before the next.

| # | What | Size |
|---|---|---|
| D4.1 | **Built 2026-11-13.** **Mutes on the phone only.** No app ever used the server's mute list, so it simply goes (endpoints, feed and notice filters, export entry, table). A mute button that hides posts and notices on the phone is a later feature, with mock-ups first. | small |
| D4.2 | **Sealed notifications.** A notification row holds only the recipient, the time and a sealed body made by the acting phone (or the node, for moderation notices): no kind, actor or target in plain. Little gain on its own while cheers, comments and follows sit in their own tables; built together with D4.4, where follow requests move into sealed notices. | medium, with D4.4 |
| D4.3 | **Private profiles' photos sealed** under the followers key, as the bio already is. Today a private profile keeps no photos on the server at all, so this is a new feature (followers would see them): screens first, the owner's call. | medium, owner's call |
| D4.4 | **Follows on the phone only, follower keys under mailbox IDs, feed reads by capability token.** The server keeps no follow table; reading a feed shows no follow. | large: **built 2026-11-13 on phase-d** (`docs/plan-d4-follows.md`, D4.4a-c); the old table goes in a later release (D4.4d) |
| D4.5 | **Live share viewers sealed** under mailbox IDs. | medium, after D4.4 |
| D4.6 | **Media in R2**, padded to size steps. Needs the storage account and a budget: waits for the owner. | later |

Each package keeps older apps working where it can and says plainly where it cannot.
