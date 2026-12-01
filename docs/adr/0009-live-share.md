# ADR 0009: Live share

Status: **accepted 2026-11-06** with the visionary's answers (end of this page).

## What it is
While you record, people you choose can see where you are, how far you have gone and for how long, until you finish. It is mostly for safety (someone at home knows where you are on a long ride or a night run) and for meeting up. Strava calls this Beacon; Garmin calls it LiveTrack.

## The privacy problem
A live position is the most sensitive thing Waypoint handles: it says where you are right now, and where you start often says where you live. So:
- The server must never be able to read positions. It only passes along locked updates and deletes them.
- Only the people you chose can unlock them, and only for this one recording.
- It stops by itself when you finish (and after a time limit if the phone dies), and nothing is kept afterwards.

## The design (recommended)
**Keys, with what Waypoint already has (no new cryptography).** At the start, the phone makes a fresh key for this recording only. It hands that key to each chosen person in a sealed envelope, the same hybrid post-quantum envelope already used for followers and club keys (`core/src/envelope.rs`). Every update is locked with that key (XChaCha20-Poly1305, `envelope::seal_content`, scope `live:<id>`, numbered so updates cannot be replayed or reordered unnoticed).

**What an update holds:** position, distance, moving time, whether you are paused, and the time. Optional: phone battery (useful for safety). Not heart rate unless you turn it on.

**How often:** every 30 seconds while moving (a few kilobytes an hour), every 2 minutes while paused. Only the newest update matters, so a missed one is simply skipped.

**Privacy zones:** inside a privacy zone the position is not sent; watchers see "In a private area" with distance and time still moving. The first and last 200 m are hidden the same way. (Turning this off for safety is a question below.)

**What the server sees:** that a live share exists, who it is for (the accounts of the people you chose), how big each update is and when it arrives. Never a position. Updates are deleted when you finish, or 12 hours after the last one if the phone went quiet.

**Watchers in the app:** a "Live now" card at the top of the Feed for the people who chose you, opening a map with your trail since the start, distance, time, last update ("2 min ago"), and a clear "Finished" when it ends. A push wakes them when it starts (content-free, as all Waypoint pushes).

**Watchers without the app (a link):** possible without giving up the lock: the link carries the key after a "#", which browsers never send to any server, and a small page the server hosts unlocks the updates in the browser. It needs a small, audited JavaScript library for the same lock (noble-ciphers, MIT, audited by Cure53) inside that page. Anyone who gets the link can watch until it expires, so the app says so plainly. This is a separate question below.

**Server work:** four calls (start, add an update, read updates, end) and the link page; a rebuild of the server.

**Phone work:** a Live share switch in a sport's options and on the Record ready screen, choosing people (from people you follow who follow you back), the sending loop inside the recording service (so it works with the screen off), the watcher card and map.

## Questions for the visionary
1. **Who can watch?** Chosen Waypoint people only (recommended to start); or also a link for people without the app.
2. **Privacy zones while live sharing:** hidden as everywhere else (recommended); or shown, because the point is safety.
3. **Battery and heart rate:** share battery level (recommended for safety, off by default for heart rate); or only position, distance and time.
4. **Starting it:** asked each time you press Start; or always on for the sports you pick.

## Decided by the visionary (2026-11-06)
- **Who can watch:** finer than "everyone who follows you back". You pick the people for each sport (or each time), and only from people who **follow you and whom you follow** (both ways). The server refuses anyone else, and stops a share at once if either of you unfollows.
- **Strict, never without you knowing:** live share runs only while a recording runs, never at any other time, and never starts by itself unless you switched it on for that sport. While it runs, the recording screen and the recording notification say "Live: sharing with Jo and Sam", and Stop sharing is one tap. Watchers cannot ask for it or turn it on. When you finish, it ends for everyone and the updates are deleted.
- **Privacy zones:** hidden by default; a switch turns that off for live share.
- **Not yet:** the link for people without the app.
