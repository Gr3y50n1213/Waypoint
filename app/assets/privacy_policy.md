# Waypoint privacy policy

Last updated 3 December 2026. Draft for review, not yet in force. It takes effect on [OWNER: the date it takes effect].

Waypoint records your workouts on your phone. This page says what Waypoint keeps, where, for how long, who can see it, and what you can do about it. In short: your activities stay on your phone; anything private that goes to a server is locked on your phone first, so the server cannot read it; what you choose to make public can be read by anyone, including the server; and nothing about you is sold, used for ads or tracked.

## Who is responsible

- Waypoint is run by [OWNER: the operator's full legal name, a person or a company], [OWNER: postal address for legal notices], [OWNER: company registration number, if a company].
- In data protection law (the EU and UK GDPR), the operator is the "controller" of the personal data the Waypoint servers hold.
- Contact for anything in this policy: waypoint@example.org [OWNER: confirm this is the address for privacy requests, or give another].
- Waypoint has no data protection officer, because the law does not require one for a service of this size. [LAWYER: confirm no DPO is needed, given that health data is handled but the server cannot read most of it.]

## The short version

- You can use Waypoint without an account. Your workouts and details about you then stay on your phone. The app still fetches maps from our server, by itself unless you turn that off (see "Maps").
- With an account, your activities, routes, heart rate, private profile, followers-only posts and messages are locked on your phone before they are sent. The server keeps scrambled data it has no key for.
- What you make public (a public profile, public post, public route, segment time or public event) can be read by anyone, including the server, the person who runs it, and Cloudflare, which carries the connection.
- No ads, no analytics, no tracking, no selling of data.

## What stays on your phone

- Your activities: routes, times, distances, heart rate, cadence, power, notes, photos you add, and how hard you said a workout was.
- Your body details, if you give them: weight, year of birth, sex, and maximum and resting heart rate. They are used for calories, heart-rate zones and training load.
- Your privacy zones and the private start areas Waypoint makes for you, settings, the sensors you paired, offline maps and your keys.
- Everything Waypoint works out from them, such as training load, records, medals, goals and zones. It is worked out on your phone.
- This is stored encrypted on your phone. Nobody who runs Waypoint can see it. It leaves the phone only if you back it up or share it, as described below.

## What is locked before it leaves your phone

If you make an account, these are sent only in locked form. Only your own devices, or the people you chose, hold the keys. The server, its host and Cloudflare cannot read them, and we cannot unlock them for anyone, including the police.

- The backup of your activities, routes, strength routines and activity details, and of your privacy zones and private start areas (these follow your health data choice, below).
- Posts, comments, photos and videos you share with your followers or a club, and your messages.
- The bio, photo, cover and medals of a private profile, and the name and description of a private club.
- Live share: where you are while you record, for the people you chose.
- Your follow list in your backup.

What the server still sees about locked items: that they exist, when they were sent, roughly how big they are (sizes are padded, so they say little), what kind of item each backup is, and a number that goes up each time you change one.

## What the server can read

The server, the person who runs it, and Cloudflare (which carries the connection) can read the following.

- Your username and display name. They are public, so others can find you.
- When your account was made, and your public keys, which let others check that messages really come from you.
- A public profile's bio, photo and cover, and the medals you chose to show. Whether your profile is public, and whether people can find it in search. Profiles start private and not findable.
- Anything you make public: public posts with everything in them (route, heart rate, distance, times, words, photos and videos), comments on public posts, public routes, segments you draw, segment times (the time, the day and the name you chose), challenge entries, and public clubs and events. A public post's photos are locked, but the key travels inside the public post, so anyone who can read the post can open them.
- Who you follow and who follows you, and who you blocked. A newer way of following, in which the server cannot see who follows whom, is being introduced. This policy will be updated when it is in use for everyone.
- Which clubs and conversations you are in, who cheered which post, when messages are sent (not what they say), and who you chose to watch a live share (not where you are).
- The plain facts around locked things: what kind of post it is and who it is for; who answered an event, and how; a private club challenge's kind, target and dates; how far you have read each chat, and whether you muted it or send read receipts.
- The notifications kept for you (for example "someone cheered your post"): the newest 1,000.
- For each signed-in device: its name (your phone's maker and model unless you change it), when it signed in and was last seen, and how it signed in (password, passkey, pairing or device key). For each passkey: its public part, the name you gave it, and when it was made and last used.
- If you turn on notifications: the push token or push address of that phone.
- An email address, only if you add one. It is never shown to anyone. [NEEDS CODE: the app has no screen to add an email address yet; server/src/email.rs exists. Remove this line if the feature will not ship.]
- Reports, as described under "Reports, moderation and automatic checks".
- A public record of account keys (the "ledger"), described under "How long things are kept".

Your password is never sent to the server in any form it could use. Waypoint signs in with a method (OPAQUE) in which the server never learns your password.

## Your internet address

- The server sees your internet (IP) address while you are connected, as any website does. Cloudflare sees it too.
- The server never writes addresses to disk or to its logs. It holds them only in its memory, to stop one address flooding the server: a count of requests per minute; of costly requests (map files, path data, pairing a device, chat requests, follow requests and email codes) per hour; and of new accounts per day.
- Each count is dropped once its time window has passed, so an address is held for at most one day, and everything is forgotten whenever the server restarts.
- If you use a VPN or Tor, the server sees that address instead.
- Asking for maps is a request like any other: see "Maps" below.

## Maps

- Maps download by themselves, with no account. This is on by default and waits for Wi-Fi unless you change it; you can switch it off under You, Offline maps.
- The app asks for standard map squares about 100 km across for where you are and where your activities start, for path data in bigger squares, and for detailed Terrain and Satellite pictures of the area about 5 km across that you are in, record in or often start from. These downloads never send your exact position.
- So the server, and Cloudflare, can see with your internet address roughly where you are or train, to within about 5 km, and while you record, that you move from one such area to the next. Looking at a part of the map that is not on your phone yet asks for that part, as closely as you zoom.
- The server keeps no record of who asked for what. It fetches map pictures from public sources itself; those sources see the server, never you.
- When you search the map for shared routes or segments, or look for the segments on one of your activities, the app asks the server for that area, signed in, with its edges rounded outward to squares of about 5 km. Nothing more exact is sent, and the server keeps no record of it.

## Health Connect

Only if you turn it on, on Android.

- Waypoint reads workouts, their routes, heart rate and distance from Health Connect, to add workouts recorded by other apps (such as Fitbit or Samsung Health) to your Waypoint log. Only the last 30 days, and only the workouts you choose.
- Waypoint writes your own recordings to Health Connect, with their heart rate and distance, only if you turn on Save to Health Connect. Routes are written only if you allow that separately.
- What Waypoint reads from Health Connect is kept on your phone like your own recordings, and locked before any backup. It is used only to show your workouts to you, and to the people you choose when you share an activity. It is never sold, never used for ads, and never given to anyone else.
- Waypoint's use of information received from Health Connect adheres to the Health Connect Permissions policy, including the Limited Use requirements.
- You can turn it off at any time in Health Connect, under App permissions. Workouts already added stay in your Waypoint log until you delete them.

## Location, sensors and the camera

- Location is used while you record, and to show where you are on the map. Waypoint does not ask for location in the background and does not follow you at other times.
- Before a route is shared, the parts inside your privacy zones, and around its start and end, are removed on your phone. Where a route starts or ends outside any zone, Waypoint makes a private area there by itself and hides the same circle around it every time, so routes from one place do not each give away a different gap. A zone where you start most, such as home, is still the strongest choice. Hundreds of routes from exactly the same spot can still narrow a place down to tens of metres, by where they leave the circle. With health backup off, each of your phones keeps its own areas, so one place can get two different gaps. You can see and forget the areas made for you on the privacy zones page.
- Bluetooth sensors, such as heart-rate straps, watches that share heart rate, footpods, bike sensors and smart treadmills, connect straight to your phone. Their readings go into your activity. Bluetooth is never used to find your location.
- Physical activity access lets Waypoint count your steps while you record, for cadence. On Android 14 and newer it is also needed to record indoors, because Android runs an indoor recording as a workout.
- The camera is used only to scan a code when you link a device. Photos and videos you add to a post come from the system photo picker, and their location and camera details are removed on your phone before they are sent.

## Notifications

- On phones with Google Play, the Google Play version of Waypoint can be woken at once through Google's push service (Firebase Cloud Messaging). The wake-up carries nothing about you: no names, no words, no account. Google learns that a phone was woken, and handles the push token under its own terms.
- If you use a UnifiedPush app such as ntfy instead, its server sees only that something changed. You choose that server.
- Without either, the app checks for news about every 15 minutes. The F-Droid version contains no Google Play services or Firebase.

## Health data and your consent

- Heart rate, effort, body details and workouts can reveal things about your health. The law treats this as sensitive: "special category" data under the GDPR, and "consumer health data" under some US state laws.
- On your phone, Waypoint uses it only for you.
- Waypoint asks for your explicit consent before it backs up health data (your activities, with their routes, heart rate and details) in locked form, and you can withdraw it at any time in Settings, Your data. Until you answer, it stays on your phone. Withdrawing stops new backups of that data and deletes the locked copies of it on the server; your phones keep their own copies. [LAWYER: confirm whether locked data the server cannot read needs article 9 consent; this draft takes the cautious answer, yes.]
- Making an activity public when it contains heart rate or other health data is your choice, one activity at a time. The first time a public activity has heart rate, the app tells you that anyone, including the server, can then read it, and leaves the heart rate out until you answer. [LAWYER: check whether article 9(2)(e), data manifestly made public by the person, applies here alongside consent.]
- For people in Washington State and other US states with health data laws, our separate Consumer Health Data Privacy Policy on the website says more.

## Why we use your data, and the legal basis

The EU and UK GDPR require a legal basis for each use. [LAWYER: confirm each basis.]

- To run your account, back up your activities, sync your devices, and deliver posts, messages, follows, clubs, events, segments and live share as you ask: because it is needed for the service you signed up for (contract, GDPR article 6(1)(b)).
- To back up health data in locked form, and to read from or write to Health Connect: your explicit consent (articles 6(1)(a) and 9(2)(a)). You can withdraw it at any time; this does not affect what was done before.
- To send notifications to your phone, and to keep an email address you add: needed for the service you turned on (article 6(1)(b)).
- To keep the service safe (limits per internet address, a small puzzle the phone solves at sign-up, lower limits for new accounts, reports, blocking, moderation and appeals): our legitimate interest, and yours, in a service free of abuse (article 6(1)(f)).
- To keep the public record of account keys (the ledger) after an account is deleted: our legitimate interest, and that of every member, in a record no server can quietly change, so nobody can swap someone's keys and read their messages (article 6(1)(f)). The entry holds no username and no content.
- To keep server backups for a short time, so data can be restored after a failure: legitimate interest (article 6(1)(f)).
- To meet legal duties, such as reporting child sexual abuse material or answering a valid court order: legal obligation (article 6(1)(c)).

Giving data is up to you. You need a username and password to make an account; without an account, Waypoint works on your phone only. Everything else is optional. Where we rely on legitimate interest, you can object, and we will stop unless the reason to continue outweighs yours, or we need the data for a legal claim.

## How long things are kept

- On your phone: until you delete it, use Delete data on this phone, or uninstall the app.
- Your account, backups, profile, posts, comments, photos, follows, club memberships and everything else listed above: until you delete them or delete your account.
- Messages: until everyone in the conversation has deleted them, or the sender's account is deleted.
- Photos and videos uploaded for a post that never arrived: one day.
- Live share: deleted when you stop it, or after 12 hours without an update.
- Signed-in devices: until you sign that device out or remove it, or until its sign-in runs out 30 days after it signed in.
- Push tokens and push addresses: until that device signs out, or the push service says the token is no longer valid.
- Email confirmation codes: kept only in scrambled form, valid for 15 minutes.
- Notifications: the newest 1,000 for each account.
- Internet addresses: in memory only, at most one day, as above.
- Reports, warnings ("strikes"), appeals and the moderation log: see "Reports, moderation and automatic checks".
- Server backups: a daily copy is kept for 14 days on the server computer, a copy made before the server is updated for 30 days, and a locked copy for 30 days off site. Something you delete can therefore remain in a backup for up to 30 days, and is then gone. If a backup has to be restored, accounts deleted since it was made are deleted again; for this the server keeps their random account numbers, and nothing else about them, for 32 days. If storage nodes are switched on (see "Who else handles your data"), they keep the three newest complete daily copies, so something you delete is usually gone from them within a few days; a computer that is switched off, or has stopped taking part, may keep old pieces, still locked, for longer.
- The fingerprint of a hidden public photo (see "Reports, moderation and automatic checks"), and the id, never the picture, of a photo taken off a post that was out: up to a year.
- The ledger: a public record of account changes, so no server can quietly swap someone's keys. For each account it holds a random account number, its public keys (those of each device, and a short fingerprint of each passkey), a scrambled stand-in for the username (never the username itself) and the day of each change, including when a device or passkey was added or removed. It is kept after you delete your account, because a record that could be edited would prove nothing. Deleting adds a "deleted" line and frees your username.
- Signed decisions to hide or show a public item: kept, so no server can quietly undo one. They name the item, not a person.

## Who else handles your data

We do not sell or share your data. A few companies handle it for us, under terms that let them use it only to provide their service ("processors"). [OWNER: confirm each one, and that its data processing terms are accepted.]

- Cloudflare: carries every connection between your phone and the Waypoint server. It sees what the server sees, and nothing more: it cannot read what is locked. It also hosts this website, and sees the internet addresses of its visitors.
- Google, through Firebase Cloud Messaging: only for the Google Play version, and only if you get instant notifications through Google. It receives the push token and the wake-up, nothing else.
- [OWNER: the off-site backup storage, for example Cloudflare R2, and the country it is in; or delete this line]: holds the daily backup, locked with a key it does not have.
- Storage nodes, only if the operator has switched them on [OWNER: delete this line if not, or say where those computers are]: people the operator has approved keep pieces of the server's daily backup on their own computers, locked with a key they do not have. They learn how large the copies are and when they were made, and nothing about who is in them.
- [OWNER: the email provider, if email confirmation is switched on; or delete this line]: sends the code that confirms your email address.
- The server itself runs on a computer controlled by the operator, in [OWNER: the country where the server and its backups are].

Others who may see data are not our processors, and act on your choice: your passkey provider (such as your phone's password manager), a UnifiedPush server you chose, Health Connect on your phone, and the people you share with.

## Data sent to other countries

- Cloudflare's network carries connections through data centres around the world, usually the one nearest you and the one nearest the server. Google's push service runs in the United States and elsewhere.
- Where data leaves the EU, the EEA or the UK, we rely on [LAWYER: the transfer tool for each processor, such as the EU-US Data Privacy Framework, an adequacy decision, or standard contractual clauses]. You can ask us for a copy of these safeguards.

## Your rights

Wherever you live, you can:

- see the data we hold about you, and get a copy in a form you can use elsewhere (access and portability);
- correct it (most of it you can change in the app);
- delete it (see "Deleting your data");
- object to uses based on legitimate interest, and ask us to limit what we do with your data while a question is sorted out;
- withdraw consent at any time, without affecting what was done before;
- not be subject to a decision based only on automatic processing that significantly affects you (see "Reports, moderation and automatic checks"). Waypoint decides reports and appeals only by automatic processing. No person looks at them. [LAWYER: whether GDPR article 22 requires a person to look on request for an automatic hide, strike or suspension; if so, this line must change.]
- complain to a data protection authority, where you live or work, or to [OWNER: the supervisory authority of the operator's country, with its website]. We would like the chance to help first.

How to use them:

- In the app: export your activities (You, Your data, Export), change your profile, delete your account.
- A copy of what the server holds about you: in the app, You, Settings, Download what the server holds. It includes what moderation decided about your things, your warnings and appeals, and how your own reports were judged. Locked items come out locked, for your phone to open; your locked backups are listed, not included, because your phone holds the originals. While a child-safety report about something of yours is still open, what was done about that item is left out until the hold ends. [LAWYER: confirm this restriction of the right of access.] It also has your ledger entries and the list of your photos and videos; the pictures themselves stay on your phone and can each be fetched again.
- By email, to the contact address above. To protect your account, we act only on a request we can tie to the account: one sent from the verified email address on the account, or confirmed by signing in to the app.
- We answer within one month. If a request is complex, we may take up to two more months, and we will tell you why within the first month. Where a US state law sets its own deadline, we keep to whichever is shorter.
- It is free, and we do not treat you differently for using your rights.

## Deleting your data

- On your phone: You, Settings (the gear), Delete data on this phone.
- On the server: You, Settings, Account, Delete account. This removes your account and everything the server holds for it, apart from what is listed on the website's Delete your account page (for example the ledger entry). Server backups age out within 30 days.
- Workouts Waypoint saved to Health Connect stay there until you delete them in Health Connect.
- No longer have the app? Install Waypoint on any Android phone, sign in with your username and password, and delete the account there. Or write to the contact address from the verified email address on your account. We cannot delete an account on the word of someone we cannot tie to it, because anyone could then delete anyone's account. The website's Delete your account page says more.

## Reports, moderation and automatic checks

- Anyone signed in can report a post, comment, message, profile, club, event, segment, segment time, route or challenge. Anyone, with or without an account, can send a notice about illegal content through the Report page on the website.
- A report keeps what was reported, the reason, when, who sent it, and how much it counted. It carries no words of the reporter's own and nothing of what they saw: the reporter only picks a reason. Once a report is settled (when the time to appeal is over, or after 90 days at most), it no longer says who sent it. Two smaller records name reporters for longer, so that groups cannot gang up on someone and false alarms are limited: which members reported together (90 days), and who started a child-safety hold (180 days after it ends). Nothing about where anyone was or which device they used.
- Weighted reports (on unless the server's operator switches them off): each report counts according to how long the reporter has been a member and how often their reports were upheld. When enough reports add up, something shared is blurred for everyone; with more, from at least three members, it is hidden and its poster gets a warning ("strike"). Strikes stop counting after 90 days. Several active strikes limit posting for a time, or suspend the account. This is an automatic decision, and no person at Waypoint reviews it. You are told which rule applied and how it was decided, and you can appeal once within 30 days, also while your account is suspended. An appeal is a second automatic count that uses only the reports of long-standing members; if it comes out low, the item is put back and the strike is cleared. Reporters are told whether their report led to anything, never who else reported. [LAWYER: GDPR article 22 may require a person on request.]
- Child-safety reports are never decided by scores. A qualifying report hides the item at once and keeps a sealed copy as evidence. If at least three independent members report it as child sexual abuse within 30 days, the copy is kept and the server sends it to the authorities itself; if they do not, the hold ends and the copy is deleted. No person opens or looks at it. Holds cover posts, comments and profile photos: a held profile's photos and bio are taken down at once and kept sealed. Messages are locked so that the server cannot see them; reporting one stops that person messaging you. [OWNER: the server sends the report only once the operator is registered with NCMEC (the code is built, ADR 0034, and off until then); do not publish this line before the registration.] If you delete your own post while someone else's comment under it is held, the post goes and the held comment alone is kept, sealed, until the hold ends. [LAWYER: ADR 0029 open points on 18 U.S.C. 2258A and false reports.]
- Notices from the website (intimate images, copyright, illegal content) act automatically when they are complete. No person reads them. An intimate-image notice removes the item within 48 hours. A copyright notice removes it, and it is put back after the waiting period if the poster sends a counter-notice, unless the sender says they have gone to court. [NEEDS CODE: the website notice form and its automatic handling.]
- Hidden public photos posted again: when a public post is hidden after reports, the server opens its photos once and keeps only a short fingerprint of each (64 bits, which cannot be turned back into the picture) for up to a year. A new public post with a photo that is nearly the same is blurred for everyone. Photos shared with followers or a club are never opened.
- The photo check on your phone: before you post, your phone checks your photos for nudity and graphic violence and, if it finds any, suggests marking the post sensitive. When you view a post, your phone checks its photos for nudity and blurs them on your screen only. No photo and no score leaves your phone. When you report a post for sexual content or violence, your phone sends only a yes or no with the report. That can add only a little to the report's weight, never enough to blur or hide anything on its own.
- How long: a report is settled when its time for a second look is over (90 days at most, longer only while a child-safety hold runs; a confirmed hold runs one year after it was confirmed, as the law requires, and then ends), and from then on it no longer says who sent it; it is deleted 12 months after that. The moderation log is deleted after 24 months, except for anything still held as evidence. Strikes and appeals are kept while the account exists. The server deletes all of these by itself every hour.
- If you delete your account, reports you made stay with your name removed. Reports about your items, and the moderation log, stay for the times above.
- Material that at least three independent members have reported as child sexual abuse is kept as evidence, sealed, for one year or as long as the law requires, even if the account behind it is deleted (a copy held after fewer reports is deleted after 30 days). The server reports it to the authorities and hands the sealed copy over only to a valid legal order, without anyone opening it. [OWNER: the server sends the report only once the operator is registered with NCMEC (the code is built, ADR 0034, and off until then); do not publish this line before the registration.]

## Children

- Waypoint is only for people aged 18 and over. For now it is offered only in the United States, by invitation.
- At sign-up, the app asks for your year of birth and checks it on the phone only. The year is not sent or kept.
- If we learn that an account belongs to someone under 18, we delete it and its data. If you think someone under 18 is using Waypoint, write to the contact address.

## For people in California and other US states

- Waypoint collects the kinds of data described above: identifiers (username, push tokens, and an email address if you add one), what you post publicly (which can include precise location and fitness data), and your requests to the server (with internet addresses held briefly in memory).
- Sources: you, and your phone.
- Purposes: running the service you asked for, keeping it safe, and meeting legal duties.
- We do not sell personal information or share it for targeted advertising, and never have. We use sensitive personal information only to provide the service you asked for.
- You can ask to know, correct or delete your data, as described above, and we will not treat you differently for doing so. Someone you authorise can ask for you, with your signed permission.
- [LAWYER: the CCPA likely does not apply below its thresholds; this section is kept as good practice. Check the wording against other state laws.]

## What Waypoint never does

- No ads, no analytics, no tracking and no third-party crash reporting.
- No selling, renting or trading of your data, and no sharing with data brokers.
- No locating people from their internet address, and no geofencing around any place.
- Activities start as Only you. You choose who sees each one, and the start and end of every shared route are hidden.

## Changes

When this policy changes, the date at the top changes, and we say so on our website before anything important takes effect. [NEEDS CODE: the app has no way to show such a notice yet.] Earlier versions stay readable in Waypoint's public source code at https://github.com/Gr3y50n1213/Waypoint.

## Contact

Questions about your data, or a request about it: waypoint@example.org [OWNER: confirm].

Post: [OWNER: postal address for legal notices].
