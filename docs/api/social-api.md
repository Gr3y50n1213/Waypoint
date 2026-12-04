# Social and platform API (built 2026-11-03)

Every call needs `Authorization: Bearer <session token>` unless marked. Ids made on the phone are 32 lower-case hex characters. Bodies and signatures are base64. "Sealed" means encrypted on the phone; the server stores it and cannot open it. Signed items use the exact messages in `core/src/signed.rs`, verified by the server with the author's published identity keys (`account-protocol.md`, "Identity keys").

## Group keys (one scheme for followers, conversations and clubs)
A **scope** (`followers/<account id>`, `conversation/<id>`, `club/<id>`) has a current **epoch**. Each member gets an **envelope** per epoch (`core/src/envelope.rs`): the 32-byte group key, sent with a hybrid key exchange to the member's identity keys and signed by whoever sealed it. When someone leaves, their envelopes are deleted and the scope is marked `needs_rotation`; a phone then makes the next epoch for those who remain. Content keeps the epoch it was sealed under, so remaining members still read old items.

## Follower keys
| Call | |
|---|---|
| `GET /v1/audience` | `{epoch, needs_rotation, missing: [usernames]}`: who needs an envelope for the current epoch (you, and each approved follower) |
| `POST /v1/audience/epochs` `{epoch, envelopes: [{username, envelope}]}` | Start the next epoch. Must be current + 1 (409 otherwise), must include yourself, recipients must be approved followers |
| `PUT /v1/audience/epochs/{epoch}/keys` `{envelopes}` | Add envelopes to the current epoch (a new follower) |
| `GET /v1/people/{username}/audience-keys` | Your envelopes from someone you follow: `{owner_account_id, keys: [{epoch, envelope}]}`. 404 if you do not follow them |

## Posts and the Feed
| Call | |
|---|---|
| `PUT /v1/posts/{id}` `{kind, audience, epoch, body, signature}` | Create or replace. `kind`: activity, route, note. `audience`: `followers` (epoch of your follower key), `public` (epoch 0, plain body), `club:<id>` (club key epoch; epoch 0 for a public club). Body up to 1 MiB. 409 when the id is someone else's |
| `GET /v1/posts/{id}` | `{id, owner, owner_account_id, kind, audience, epoch, body, signature, created_ms, updated_ms, cheers, cheered, comments}`; 404 when it does not exist or is not for you |
| `DELETE /v1/posts/{id}` | Owner only |
| `GET /v1/people/{username}/posts?before=&limit=` | Their posts you may see, newest first |
| `GET /v1/feed?before=&limit=` | Yours, people you follow, and your clubs', newest first; no one blocked or muted. `next` continues (see below) |

## Media (photos and videos in posts)
Each photo or video is made on the phone (a fresh WebP of at most 2048 px with no camera data, location or colour profile, or at most a minute of 720p HEVC, H.264 on a phone with no HEVC encoder in hardware, with its location, camera and dates blanked by `core::media::scrub_mp4`), sealed with its own random key (`core::media::seal`, XChaCha20-Poly1305 bound to the item id), and sent before its post. The keys travel inside the post body, which is sealed for the post's audience, so whoever may read the post can open its media and nobody else can, the server included.

| Call | |
|---|---|
| `PUT /v1/media/{id}?post={post id}` (raw sealed bytes) | Stores an item for one of your posts, or one you are about to send. Up to 48 MiB; at most 8 items a post (5 photos or videos, a video's still, two map pictures); 507 when your media space is full (2 GiB by default, `WAYPOINT_MEDIA_QUOTA_MB`). 409 when the id is someone else's, 403 for someone else's post |
| `GET /v1/media/{id}` | The sealed bytes, to the owner always, to anyone else only while they may see the post (the same check as reading the post: audience, blocks, hidden posts). 404 otherwise, also before the post arrives |
| `DELETE /v1/media/{id}` | Owner only |

Deleting a post deletes its media; deleting the account deletes everything. Items whose post never arrived are removed after a day.

A shared activity's body may carry `media` (the items, with `id`, `key`, `kind`, `w`, `h`, `ms`, `poster`), `text`, `show` (`kind`: map, route or none; `style`: standard, terrain or satellite; `photo_first`), `maps` (pictures of the route on the map, light and dark, drawn on the owner's phone) and `segments` (the route in pieces where privacy zones cut it). With `show.kind` none, no route is sent at all. A note (`kind` note) carries `text` and `media`.

## Cheers, comments, notifications
Muting is the phone's own (plan-d4.md, D4.1): the server keeps no mute list. The app has no mute
button yet; one would hide posts and notices on the phone.
| Call | |
|---|---|
| `POST` / `DELETE /v1/posts/{id}/cheer` | Cheer or take it back (once per person) |
| `GET /v1/posts/{id}/cheers` | Who cheered |
| `PUT /v1/posts/{id}/comments/{comment id}` `{epoch, body, signature}` | Sealed under the post's key epoch (plain, epoch 0, on a public post); signed by the author |
| `GET /v1/posts/{id}/comments`, `DELETE .../comments/{comment id}` | Delete: the comment's author or the post's owner |
| `GET /v1/notifications?after=` | `{notifications: [{id, kind, actor, target, created_ms, read}], unread}`. Kinds: follow, follow_request, follow_approved, cheer, comment, club_request, club_join, club_approved, club_invite, conversation, rsvp. Who did what to which item only, never content. Kept: the latest 1000 |
| `POST /v1/notifications/read` `{up_to}` | Marks read |

## Clubs and events
| Call | |
|---|---|
| `POST /v1/clubs` `{public_key, name, description, public, join_policy}` | The id is the fingerprint of the club's own identity keys (made on the founder's phone). `join_policy`: open, request, invite. You become the owner |
| `GET /v1/clubs?q=` | Public clubs by name (2+ characters); with no text, your own clubs |
| `GET` / `PUT` / `DELETE /v1/clubs/{id}` | View (public clubs, or yours); edit (admins); delete (owner, with its posts and keys) |
| `POST /v1/clubs/{id}/join`, `POST /v1/clubs/{id}/leave` | Join answers `active` or `requested`; an invitation makes it `active`. The owner must hand over the club before leaving it (409); one who is the only member deletes it instead (409) |
| `GET /v1/clubs/{id}/members?status=` | Members; admins can list `requested` and `invited` |
| `POST /v1/clubs/{id}/members/{username}/{action}` | approve, decline, invite, remove (admins); make_admin, make_member, make_owner (owner) |
| `GET` / `POST /v1/clubs/{id}/keys`, `PUT .../keys/{epoch}`, `GET .../keys/status` | The club key, as for followers; admins seal. Each envelope says who sealed it |
| `GET /v1/clubs/{id}/posts` | Members only |
| `PUT /v1/events/{id}` `{audience, epoch, body, starts_ms, ends_ms}` | Personal (public or followers) or a club's (admins). The body (title, place, details) is sealed unless public; the times are visible to the server, for listing |
| `GET` / `DELETE /v1/events/{id}`, `PUT /v1/events/{id}/rsvp` `{status}`, `GET /v1/events/{id}/rsvps` | going, maybe or no |
| `GET /v1/clubs/{id}/events?from=`, `GET /v1/events?from=` | A club's coming events; yours (your clubs, people you follow, your answers) |

## Messages
| Call | |
|---|---|
| `POST /v1/conversations` `{id, members: [usernames], envelopes}` | Direct (one other) or group (up to 50). Each other member must follow you or be followed by you; no blocks. Epoch 1's envelopes for everyone, you included |
| `GET /v1/conversations`, `GET /v1/conversations/{id}` | List with unread counts; detail with read markers of members who share them |
| `PUT /v1/conversations/{id}/messages/{message id}` `{epoch, body, signature}` | Must use the current epoch. Sending the same id again returns its place (`seq`); an id already used by someone else or in another conversation is 409 |
| `GET /v1/conversations/{id}/messages?after=` | In order, 100 at a time |
| `POST .../read` `{seq}`, `PUT .../settings` `{muted, receipts}`, `POST .../leave` | Leaving marks the key for rotation; the last one out deletes the conversation |
| `POST .../members` `{username}`, `DELETE .../members/{username}` | Group admins |
| keys: as for clubs, any member may make the next epoch | |

## Segments, routes and challenges (public by choice)
| Call | |
|---|---|
| `POST /v1/segments` `{id, name, sport, points: [[lat, lon]]}` | 100 m to 100 km, up to 5000 points |
| `GET /v1/segments?bbox=min_lat,min_lon,max_lat,max_lon`, `GET /v1/segments/{id}`, `DELETE` | Area at most 2 degrees each way. Delete only while nobody else has an effort on it |
| `PUT /v1/segments/{id}/efforts/{effort id}` `{elapsed_ms, day, display_name, signature}` | Matched on the phone; only the time, the day and a chosen name, never the track. Refused when faster than believable for the sport |
| `GET /v1/segments/{id}/leaderboard?period=all|year|month` | Each person's best, top 100 plus your own place |
| (removed 2026-12-03) | Segment times are reported with `POST /v1/reports`, kind `effort`, weighed like every other report. The old address let five new accounts hide any time |
| `PUT` / `GET` / `DELETE /v1/routes/{id}` `{name, sport, body, points}`, `GET /v1/routes?bbox=` | Public routes |
| `POST /v1/challenges` `{id, title, kind, sport, target, starts_ms, ends_ms, club_id?}` | kind: distance (m), time (s), climb (m), count |
| `GET /v1/challenges`, `GET /v1/challenges/{id}`, `PUT` / `DELETE .../entry` `{display_name, value, updated_ms, signature}`, `GET .../standings` | |

**Owner signatures (built 2026-11-13 on branch phase-d, plan-d2.md D2.2).** A new segment, shared
route, challenge or event version may carry `signature`: its writer's identity-key signature over
exactly what was sent (`core/src/signed.rs`: `segment`, `public_route`, `challenge`, `event`; a
line is hashed point by point as 64-bit IEEE values, so phone and server agree to the bit; a
private club's challenge signs its sealed title). The server checks it against the writer's
published keys (400 if it does not match, or no keys are published) and refuses a signed name or
title that would be stored changed (trimmed, control characters). A single item's page
(`GET /v1/segments/{id}`, `/v1/routes/{id}`, `/v1/challenges/{id}`, `/v1/events/{id}`) carries
`signature` (and, for an event, `signed_by`: who wrote that version), so anyone can check it with
the writer's keys; lists leave it out. Without `signature` an item is still taken, as made before
signatures (older apps), and its page carries none; requiring it is a later server setting, once
every app signs. The app signs all four, and sends unsigned only when the identity keys cannot be
opened at that moment.

**Versions and signed deletions (built 2026-11-13 on branch phase-d, plan-d2.md D2.3;
`server/src/versions.rs`).** Writes of posts, comments, segment efforts, shared routes, segments
and events may carry `version` and `stamp`: the writer's signature over
`signed::version_stamp(kind, id, parent, version, the item's own signed message)` (parent: a
comment's post, an effort's segment). Their DELETE may carry `{version, signature}` over
`signed::deletion(kind, id, parent, version)`, signed by whoever deletes (a post's owner may
delete others' comments). The server keeps each item's version, and its deletion, after the item
goes (`item_versions`, no times beyond the version itself). A version must go past the stored
one, deletions included (409; `GET /v1/versions/{kind}/{id}` gives `{version, deleted,
deletion?}`); once versioned, an unversioned write or deletion is refused (400 "update the app");
an item comes back only past its deletion. The app uses the time in milliseconds as the version,
and once more past the server's version after a 409 (a clock behind).

## Push
`PUT /v1/push` `{kind: "unifiedpush", endpoint: https URL}` or `{kind: "relay", endpoint: FCM token}`; `DELETE /v1/push`; `GET /v1/push` `{registered, relay_available}`. One target per device. A push carries the word `ping` and nothing else; the phone then fetches. At most one per person every 20 seconds. Addresses on private or local networks are refused and redirects are not followed. The relay (`WAYPOINT_PUSH_RELAY_URL`, optional `WAYPOINT_PUSH_RELAY_TOKEN`) receives `{"token": ...}` and holds the Google credentials.

## Email (optional)
`GET /v1/me/email` `{available, email, verified}`; `PUT` `{email}` sends a six-digit code (503 when the server has no mail service); `POST /v1/me/email/verify` `{code}`; `DELETE`. Codes: hashed, 15 minutes, 5 tries, 5 sends an hour.

## Safety
**Hides are signed verdicts (built 2026-11-13 on branch phase-d, plan-d2.md D2.4).** When a host hides or shows an item (review page or `waypoint-server admin hide|unhide`), the node signs a verdict, `signed::verdict(kind, id, hidden, version)` with its own key (the version is the time in ms, past any earlier verdict on the item), and keeps the latest. `GET /v1/verdicts/{kind}/{id}` (signed in) gives `{kind, id, hidden, version, node, signature}`, 404 when there is none, so anyone can check who decided and that no node flipped the flag by hand. Phones check verdicts once items come from more than one node (D3).

`POST /v1/reports` `{kind, id, code?, revealed?, check?}` → 201 always. `code` is the reason as one of spam, harassment, danger, private, sexual, child, other (none: other; anything else is 400). kind: profile (id: the username), post, comment, message, club, event, segment, effort, route, challenge. `reason` (the words a reporter typed) is still accepted from older apps and dropped at once: nobody reads reports (ADR 0029), so the server keeps no report text; a new app should leave it out. `revealed` is what the reporter saw in a sealed item, kept only until the report settles. 20 reports a day. A report settles when its item is put back, when an appeal is decided, 30 days after its item was hidden with no appeal, or after 90 days with no action; it then keeps no reporter (so it drops out of the reporter's export). Hosts never see who reported whom: the owner's page and `waypoint-server admin reports` show counts and what the system did. For a legal order the host can still hide items, clear a profile and suspend an account by command (`host-guide.md`), and make invite codes (`WAYPOINT_REGISTRATION=invite`; registration steps then take `invite`, and `/v1/manifest` says `registration: invite`).

**Moderation by weighted reports** (ADR 0028 and 0029, `server/src/moderation.rs`; on unless `WAYPOINT_MODERATION=off`). Nothing waits for a person. Each report is weighed by the reporter's trust; the item's score blurs it (`sensitive: true` on a post) and then, with the hide score from at least three different reporters (each counting at most 1.0; reporters who keep reporting together count as one), acts on it:
- post, comment, shared route, segment, segment effort, challenge: hidden for everyone, a strike, notice `moderation` (target `kind:id`);
- profile: its photos, cover and bio are cleared (the name stays), a strike, notice `moderation_profile` (target `profile:<username>`); new photos reported again by three others are cleared again;
- club: hidden (out of search, no new members, only members still see it), no strike, notice `moderation_club` to its owner (target `club:<id>`);
- event: hidden (only its creator still sees it, no new replies), no strike, notice `moderation_event` (target `event:<id>`);
- message: the server cannot read it. At once, the reporter and the sender can no longer message each other: a direct conversation between them refuses new messages (403 "you cannot message this person") and neither can start or add the other. `GET /v1/message-stops` → `{people: [usernames]}` lists the stops your reports made; `DELETE /v1/message-stops/{username}` lifts one (204; 404 if there is none; only the reporter can). When three or more independent members (accounts not made in the same week, not reporting together) have reported one sender's messages within 30 days, together past the hide score, the sender gets one strike, notice `moderation_messages` (target `messages:<case id>`), appealable as kind `messages`. Nothing else ever follows from message reports.
- A child-safety report of a post or comment from a qualifying member holds it for 30 days (no strike, nothing sent, the poster is not told). When the hold lapses the post stays hidden and the poster gets notice `hold_lapsed` (target `post:<id>` or `comment:<id>`); the app shows "Your post was hidden after a report. You can delete it or ask for a second look." It counts nothing against the poster.
- Every moderation notice carries `rule` (the community-rule code that decided it: the reason code with the most counted weight among the reports behind it; `child` for a child-safety hold) and `decided` (how: `reports` for weighted member reports, `hold` for a child-safety hold, `appeal` for a decision on appeal; `notice` is kept for the website notices still to come) in `GET /v1/notifications`, beside `id, kind, actor, target, created_ms, read`. Both are absent on other notices. `actor` is always empty on these: no notice names anyone.
- Reporters learn the outcome, naming nobody and nothing about other reporters: when an item they reported is acted on (hidden, cleared, or a message strike), each reporter whose report counted gets `report_upheld` (target `kind:id` of the item they reported, `message:<id>` for one of their reported messages; `rule`, `decided: reports`). When their report settles with nothing done about the item (90 days, not hidden, blurred or held), or the item is put back on appeal, they get `report_no_action` (target the item, or `messages` for a message case; `decided: reports` or `appeal`). A blur gives no notice; reports behind a child-safety hold get none while it is on.

`GET /v1/me/standing` → `{standing: good|followers_only|one_post_a_day|suspended, strikes: [{kind, id, rule?, decided, given_ms, ends_ms, appeal_until_ms?}], hidden: [{kind, id, rule?, decided, hidden_ms, strike, appeal_until_ms?}]}`; `rule` and `decided` as on the notices (`rule` is `child` and `decided` is `hold` after a lapsed hold), and `hidden` lists everything of yours hidden by reports in the last 90 days. `POST /v1/appeals/{kind}/{id}` (the owner of what was hidden, once, within 30 days) → `{outcome: restored|kept}`, or `waiting` only while a child-safety hold is on (not used up). The second look counts only long-standing members (weight 0.8 or more): kept with the hide score from three different ones; otherwise restored (blurred if they still reach the blur score), and the reporters are overturned only when long-standing members reported it and found too little. 404 when there is nothing to appeal, 409 when it was appealed already, 410 when the time has passed. With two active strikes a public post is 403 for a week; with three, a second post in a day is 429; four or more suspend until fewer than four count (strikes fade after 90 days, and a won appeal clears one). A suspended account signs in to an appeal-only session: docs/api/suspended-session.md.

Blurs, hides and their notices happen at a random moment within the hour after the deciding report, so the time does not point to who reported (child-safety holds act at once, silently).

**App changes these need (server built 2026-11-17, branch moderation-rules; the app is not changed yet):**
- Reports: stop sending `reason` text (it is dropped; send `code`). Say nothing about a person reading it.
- Notices: handle `moderation` for any kind in the target (`post`, `comment`, `route`, `segment`, `effort`, `challenge`), and the new kinds `moderation_profile`, `moderation_club`, `moderation_event`, `moderation_messages`, `hold_lapsed` (wording: "Your post was hidden after a report. You can delete it or ask for a second look."), `report_upheld` and `report_no_action` (to reporters). Show the new `rule` and `decided` fields. Kinds starting `club_` are unchanged, so `moderation_club` must not be opened as a club invitation.
- Standing: show `rule` and `decided` on strikes and the `hidden` list (the HiddenPostPage), with an appeal button while `appeal_until_ms` is set; an appeal answers `restored` or `kept` (`waiting` only during a hold).
- Messages: after reporting a message, say that neither of you can message the other until you lift it; list and lift stops with `GET /v1/message-stops` and `DELETE /v1/message-stops/{username}`.
- Suspended accounts: on `suspended: true` at sign-in (or on `GET /v1/me`), show the appeal-only screen (docs/api/suspended-session.md).

## Export
`GET /v1/me/export`: everything the server holds about the account as one JSON document, sealed items as stored. Encrypted backups are listed by id and fetched with `GET /v1/blobs/{id}`. 10 an hour for each account.

## Deletion
`DELETE /v1/me` (a recent login) removes the account and, through the database's cascades, its profile, photos, identity keys, follows, blocks, follower keys, posts (and everyone's cheers and comments on them), its own cheers and comments, notifications, club memberships, events, RSVPs, conversation memberships and the messages it sent, efforts, public routes, challenge entries, push targets, email, and sessions. Clubs and conversations it started go on for the others. Segments it drew stay for others without its name. Tested: no table holds the account id afterwards. The one exception, by design, is the ledger (`docs/api/account-protocol.md`): an account that has ledger entries keeps them (its random ID, public keys, name label and days), plus a Delete entry the node adds, since the log is append-only.

## Maps
`GET /v1/maps/{square}` (signed in): `square` is the south-west corner of a one-degree square, like `n48e002`. `200` the PMTiles file; `202` being cut, ask again after `Retry-After` (20 s); `503` it failed, wait `Retry-After` (600 s); `404` this server has no map source; `400` not a square. See `docs/maps.md`.

## Follows the server cannot see (built 2026-11-13 on branch phase-d, plan-d4-follows.md D4.4b)
Running beside the old follow endpoints until every app has moved over (`server/src/inbox.rs`,
`core/src/notes.rs`).
| Call | |
|---|---|
| `POST /v1/inbox/{username}` `{note}` (**no sign-in**) | A sealed note (`notes::seal`: follow request, unfollow, mailbox hand-over), at most 16 KiB. 30 an hour per network address, 2000 a day per recipient; each recipient keeps its newest 1000. Wakes the recipient's phones without a notice row. |
| `GET /v1/inbox?after=N`, `POST /v1/inbox/clear` `{up_to}` | The recipient's own notes, oldest first, 200 at a time. |
| `PUT /v1/mailboxes/{id}` `{epoch, envelope}` | The owner leaves a follower key, sealed to the follower, under a 64-hex mailbox ID; only for an epoch it has; a mailbox belongs to the owner who first filled it. |
| `GET /v1/mailboxes/{id}` (**no sign-in**) | `{envelopes: [{epoch, envelope}]}`, newest first; an unknown ID answers the same as an empty one. |
| `DELETE /v1/mailboxes/{id}`, `GET /v1/mailboxes` | The owner empties one (a follower removed), or lists its own with the newest epoch in each (to see which lack the newest key). |
| `PUT /v1/feed-token` `{epoch, hash, signature}`, `GET /v1/people/{username}/feed-token` | The owner publishes the SHA-256 of its followers' feed token (`notes::feed_token`), signed (`notes::token_message`); anyone can fetch it to check. |
| `X-Feed-Token: <base64>` on `GET /v1/people/{username}/posts` (then **no sign-in needed**), `GET /v1/posts/{id}`, cheers and comments | Opens the owner's followers-only posts (still sealed). A signed-in cheer or comment with it tells the server that account can read the owner's posts. |
| Chat requests | Starting a chat (or adding someone) whom the server's old follow list does not connect you with makes them a member with `accepted = 0`: a **chat request**. It stays out of their `GET /v1/conversations` and their notices (the phone is only woken); `GET /v1/conversations?requests=true` lists them, `POST /v1/conversations/{id}/accept` takes one, leaving declines it. The app accepts requests from people its own follow list connects it with, and checks the same before starting a chat, so the rule people see stays "people you follow or who follow you". Blocked people are refused as before. |
| Live share viewers | The owner's phone chooses them (it offers only people it follows both ways); the server refuses only blocked people. `DELETE /v1/live/{id}/viewers/{username}`: the owner takes one viewer off at once. |
| `PUT /v1/profile/counts` `{followers, following, requests}` | The owner's phone reports its own counts from its follow list; profiles show those instead of the server's old table. |

## Pages of posts

`/v1/feed`, `/v1/people/{username}/posts` and a club's posts answer one page, newest first. A page
ends when it holds `limit` posts or about 4 MiB, and always on a whole millisecond. When older
posts remain, `next` is where they start: ask again with `before={next}`. A page can hold fewer
than `limit` posts and still have a `next`; only a missing `next` means there are no more.

## Limits (2026-12-01)

- 507: the account keeps as many of that kind of thing as the server allows, or the server is
  full. This covers segments, efforts, challenges and entries, clubs, group keys and mailboxes,
  besides backups and photos.
- An upload (backup item, photo, video) without a valid session is answered 401 before its body
  is read.
- Ten push targets are kept per account, the newest.
- A challenge ends at most ten years ahead.
- An item's id that a child-safety hold was ever on, or that belonged to another account's
  deleted item, is refused (409).
- 503 with `{"kept": true}` (a cluster only): the change is made and is still being copied to the
  other nodes. It must not be sent again blindly.
