# Profiles, sharing a profile, and following (design, 2026-11-03)

Status: **approved; build order step 1 is built** (profiles, follow graph, search, QR code, screens, photos), **and the first half of step 2**: identity keys, the fingerprint in version 2 profile codes, the safety code, and remembered keys with warnings. Follower group keys, shared activities, the Feed, cheers and comments are not built yet. Wireframes: `docs/design/wireframes/profile-screens.html`. This follows PLAN.md sections 4.3, 4.4, 4.6, 7 and 18.5 and UI-SPEC 5.7.

## What the person wants
- A profile that is **public or private**, chosen by the person.
- A **QR code and a link** a friend can scan or tap to land on the profile and follow.
- Account deletion that is complete and honest.

## The model

### A profile
| Field | Who can see it |
|---|---|
| Username | Anyone who has the code, the link, or finds the account (it is the address) |
| Display name (optional) | Same as username |
| Bio, sports | Public profile: anyone. Private profile: approved followers only (needs follower keys, below) |
| **Cover photo and profile picture** | Public profile: anyone. Private profile: approved followers only. Everyone else sees a default contour-pattern cover and the person's initials |
| Counts (followers, following) | Public profile: anyone. Private: approved followers only |
| Activities | Only those the owner shares, to the audience chosen per activity (Only me by default; Followers; Anyone) |

**Visibility is one switch: Public or Private. The default is Private.**
- **Public profile.** Following is immediate. Anyone can see the name, bio and the activities marked "Anyone".
- **Private profile.** Someone who finds it sees the username, display name and a plain locked state with **Request to follow**. The owner approves or declines each request. Approved followers see the bio, counts and "Followers" activities.

**Findable by name** is a second, separate switch, **off by default**. A profile that is not findable cannot be found by searching, but anyone given its code or link can still reach it. Handing someone the code is the owner's own act of consent.

### The look: a social page
A profile reads like the social pages people know, in Waypoint's own flat style: a **cover** across the top, the **profile picture** overlapping it, then name, username, visibility, bio, counts, the sports the person does, a **This month** strip from their log, and **Shared** activity cards with a small route drawing, stats and the audience. A person with no photos gets a contour-line cover drawn in the theme's colours and an initials picture, so a profile always looks finished.
- **Photos** are picked from the person's own photos on the phone, cropped on the phone, and have their location data removed before anything is stored. Size is capped and the picture is re-encoded on the phone.
- **Where they live:** a public profile's photos are stored by the server in the clear, because the person chose to make them public. A private profile's photos are encrypted to followers (needs follower keys), so until then a private profile has no photos shown to anyone but its owner.
- **No photos until needed:** nothing here needs a camera or the photo library until the person taps Change photo. The system photo picker is used, so Waypoint gets only the one picture chosen, with no library permission.
- **Reporting and removal:** a public photo can be reported from the profile menu; a server operator can remove a reported public photo. This is part of why public photos are not end-to-end encrypted.

### Profile tabs: Activities, Stats, Photos
- **Activities**: the shared activity cards (route drawing, distance, time, pace, audience).
- **Stats**: this week as a bar chart, records (best 1 km, 5 km, 10 km, longest per sport), and the split between sports this year. All computed on the phone from the person's own log.
- **Photos**: a grid of activity photos the person chose to show, one switch per photo.
- Each of Records, This week, Sports and Photos has its own show/hide switch; all are hidden from strangers on a private profile. Optional chips under the bio show a weekly streak and milestones. No rankings and no points.
- A public profile also shows **followed by people you follow** (avatars and a line) so a stranger can tell who they are.

### Sharing: the code and the link
- **QR code** and **link** carry the same text: `waypoint-profile:1:<username>@<server>:<fingerprint>`, shown as a link `https://<server>/u/<username>` that opens the app when it is installed.
- The **fingerprint** is a short hash of the account's public identity keys. The scanning phone pins it on first sight and warns loudly if it ever changes (PLAN threat 8, key substitution by a malicious server). The server cannot show a scanner someone else's profile under the same code without the fingerprint failing.
- Scanning opens the profile with the right button: **Follow** (public), **Request to follow** (private), **Requested**, **Following**, or nothing for your own profile.
- The code reveals nothing that the profile does not already show to a stranger. A private profile's code shows the locked state.

### Following
- Follow, request, approve, decline, unfollow, remove a follower, block. Blocking removes both directions and stops requests.
- No algorithmic feed: the Feed stays chronological over people followed.
- The server stores the **social graph** (who follows whom). This is the honest limit in the threat model; the Privacy center says so, and hiding it comes later.

## What is protected, and what the server sees
- **Server sees:** usernames, display names, visibility and findable flags, the follow graph and request states, and public profile fields. All of this is already visible to the people it is shown to.
- **Server cannot see:** private profile fields and any activity shared to followers. These are encrypted to followers.

### Follower keys (needed before private fields or shared activities exist)
1. Each account gets **identity keys**: X25519 + ML-KEM-768 to receive, Ed25519 + ML-DSA-65 to sign (the hybrid suites of ADR 0002). Created on the phone, public halves published, secret halves wrapped by the master key like everything else. Added devices receive them through the pairing step already built.
2. Each owner has a **follower group key** with an epoch number. Approving a follower wraps the current key to that follower's public keys. Removing or blocking a follower **rotates** the key (a new epoch); new content uses the new epoch (PLAN 4.3).
3. A shared activity is the activity's own data key wrapped under the follower group key. Revoking cannot un-share what was already seen, and the app says so.

Until step 1 to 3 are built, **private profiles show the username and display name only**, and "Followers" as an activity audience stays unavailable (it already says "Sharing arrives with accounts" on the Save screen).

## Deleting the account (built, extended)
Done: `DELETE /v1/me`, password and a login in the last 5 minutes, everything on the server removed, activities stay on the phone. Extended with profiles:
- The **profile, follow edges, requests, shared copies and blocks** are removed with the account (the same transaction).
- Others see "This account no longer exists" at the old link. The username can be registered again; a new account with the same name has a different fingerprint, so anyone who had pinned the old one is warned, not fooled.
- Before deleting, the screen offers **Export everything** (all activities as files) as an optional first step. That is a local feature still to build.

## Build order
1. **Profiles and the follow graph on the server and in the app** (this design): profile fields, visibility, findable, follow/request/approve/decline/remove/block, search for findable names, the profile and follow screens, the code and link. Private profiles show the name only.
2. **Identity keys and the fingerprint** (pinning), then the follower group key and epochs.
3. **Shared activities and private profile fields** over those keys; the Feed.
4. Cheer and Comment; notifications.

## Decisions needed
1. **Default visibility**: Private (recommended) or Public.
2. **Findable by name**: default Off (recommended).
3. **Private profile before follower keys**: show the name only, with a clear locked state (recommended), or hold the whole feature until follower keys exist.
4. **Link domain**: needs the server's address, so links wait for your subdomain. Codes and the in-app flow work without it.
5. **Export before delete**: offer it as an optional first step (recommended).
6. **Photos on a private profile**: visible to approved followers only (recommended; strangers see the pattern and initials), or visible to anyone like most apps.
7. **Public photos**: stored by the server in the clear, with reporting and removal (recommended), because a public profile is public by choice.
