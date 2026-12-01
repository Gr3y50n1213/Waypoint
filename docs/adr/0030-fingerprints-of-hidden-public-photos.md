# ADR 0030: fingerprints of hidden public photos (2026-11-17)

## Status
Decided 2026-11-17 under the owner's delegation ("I'll let you figure it all out"; "Go ahead and
work on all of that", which named re-blurring a reposted hidden photo). Safety review L5.

## Context
Scores are kept per item, so a post hidden after reports could be deleted and the same photo
posted again, starting clean (the strike stays). Until now the server never decoded a picture:
post media arrive sealed, and profile photos are checked by their JPEG headers only.

## Decision
- When a **public** post is hidden after reports (or held after a child-safety report), the
  server opens its photos once, with the keys that are in the public post body anyway, and keeps
  a 64-bit difference hash of each (`photo_marks`). The picture is not kept, and the hash cannot
  be turned back into it.
- When a new public post is stored, and only while some fingerprint is kept, its photos are
  fingerprinted off the request and compared; one within 6 bits of a kept fingerprint blurs the
  new post for everyone ("blurred", as enough reports would). Nothing else happens: no strike,
  no hide. The poster is told why at once (notice `photo_match`: change the photo or delete the
  post). There is no appeal of the blur itself (decided 2026-11-17, safety first): it only adds
  "tap to show", and an automatic second look would have nothing new to judge, so it would only
  be a way round the blur. Instead, which hidden post caused each blur is kept
  (`photo_match_blurs`), and when that post is put back (an appeal, a lapsed hold) the posts
  blurred for looking like it are unblurred. A blur that reports would also have made stays.
  The poster can be reported, and appeal a hide, as usual. Fingerprints of new posts are
  dropped after the comparison.
- A fingerprint goes when its item is put back on appeal, when a child-safety hold lapses and
  the post is no longer hidden, and after a year. A lapsed hold leaves the item hidden (decided
  2026-11-17, safety first): its owner is told and may ask for a second look, which puts it back
  unless long-standing members' reports alone would hide it; until then its fingerprints stay. A near-blank picture (flat, dark or
  overexposed: fewer than 8 bits set or unset) gives no fingerprint, because it would match
  every other near-blank photo.
- Followers-only and club photos are never opened: they stay sealed from the server.
- Only WebP stills (what the app writes), at most 2048 pixels a side (the app's own limit);
  anything else is skipped before its pixels are decoded. The decoder's own memory limit covers
  metadata only, so the side limit is what bounds memory: 16 MB per picture.
- The work never runs inside a request or under the database lock (full review 2026-11-17):
  hiding a post and storing a public post only queue a job (`photo_work`, one per post, so
  repeated edits are one job), and one worker at a time takes the jobs. Decoder: `image-webp` =0.2.4 (pure Rust, MIT OR
  Apache-2.0, docs/dependencies.md).

## Consequences
- A lazy repost is caught; a cropped, flipped, repainted or followers-only copy is not. Strikes
  remain the main brake on repeat posting.
- The server now decodes untrusted pictures, on public posts only. The decoder is pure Rust (no
  memory unsafety in our use), limited to 2048 pixels a side, and runs one picture at a time
  off the request thread, outside the database lock.
- The privacy policy and docs/what-the-server-sees.md say so.
