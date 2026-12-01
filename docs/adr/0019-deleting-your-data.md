# ADR 0019: Deleting your data, on the phone and on the server

Date: 2026-11-08. Status: accepted (the visionary asked the project lead to work out the logic:
whether deleting an account should also clear the phone, whether to offer deleting only the
phone's data, and whether "delete my data but keep the account" makes sense).

## Context
Until now there were two ways out: Sign out (everything stays on the phone) and Delete account
(the account and every backup on the server go; the phone keeps its activities). Nothing cleared
the phone itself. The visionary had deleted the A13's account on the server and wanted the phone
to keep its data, and also wanted a way to clear a phone completely.

## Decision
Two actions, each saying plainly what stays:

- **Delete data on this phone** (Settings, last, red and on its own; was You, Your data). Clears everything Waypoint keeps on the phone:
  activities, routes, photos, settings, sensors, offline maps and keys, the way Android's Clear
  storage does (`ActivityManager.clearApplicationUserData`); Android closes the app.
  - Signed in: it backs up first and says whether that finished, signs this phone out, and says
    the account and backup stay on the server, so signing in again brings the activities back.
    If the backup did not finish, or backup is off on this phone, it says what would be lost
    and asks for a tick before Delete works.
  - No account: it says the activities are gone for good, points to Export, and asks for a tick.
- **Delete account** (You, Account). Deletes the account and every backup on the server, as
  before; then asks whether to keep the activities on this phone. Keeping them is the default
  (with the backup gone, the phone holds the only copy); deleting them asks once more.
- Workouts saved to Health Connect stay there in both cases: they belong to Health Connect, and
  the person removes them there.

Not offered: **delete the backup but keep the account.** It would leave an account with nothing
behind it, and the next sync would upload the phone's activities again. Someone who wants a fresh
start deletes the account and makes a new one.

## Consequences
- The privacy policy's "Deleting your data" section names both places.
- Clearing uses Android's own call, so nothing Waypoint keeps can be forgotten by a list kept by
  hand; iOS, when it comes, needs its own equivalent.
- Google Play also needs a web page to ask for account deletion without the app
  (docs/google-play.md); that comes with the hosted privacy policy.

## Update 2026-11-10 (polish pass, stage 3)
On the phones the old flow misbehaved (docs/plan-polish-pass.md 1.6): it could say "Everything is
backed up" while a backup was still uploading; the sheet closed at once and the app vanished, which
looked like a crash; a failed wipe was swallowed; and an expiring sign-in changed the words midway.
Now:
- "Back up first" waits for the end of a backup already running and one more after it, so
  "backed up" is true. Delete stays off while it runs; after 20 s the sheet offers "Delete without
  waiting", which then asks for the same tick as an unfinished backup.
- Pressing Delete opens a screen with the real steps (Backed up, Signing out, Clearing this phone)
  that cannot be left while they run. Signing out gives up after 10 s (the server forgets the
  sign-in when it expires). If clearing fails, it says so, with Try again, Close, and Android's own
  Clear storage as the way out.
- Opened again after its data was cleared, Waypoint says "This phone is cleared" with Sign in and
  Start without an account. Clearing leaves nothing to remember it by, so this is inferred: no
  saved settings at all, Waypoint installed more than 15 minutes ago, not signed in, and no
  activities. A new install, or someone updating from an old version, just opens. Shown once.
