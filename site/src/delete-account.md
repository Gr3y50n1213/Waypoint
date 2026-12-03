# Delete your Waypoint account

Draft, 16 November 2026. You can delete your account at any time. This page says how, what goes, and the few things that stay, and why.

## In the app
Open **You**, then **Settings**, then **Account**, then **Delete account**, and confirm by signing in again with your password or passkey. It happens at once.

The app then asks whether to keep your activities on this phone. Keeping them is the default, because with the backup gone the phone holds the only copy.

## Without your phone
Your account is not tied to one phone. Install Waypoint on any Android phone, sign in with your username and password, and delete the account as above. If you also lost your password, sign in with your recovery key.

If you cannot do that:
- Write to waypoint@example.org [OWNER: confirm] from the verified email address you added to your account, and give your username. We delete the account within 30 days, and write back when it is done. [NEEDS CODE: the app has no screen to add an email address yet (server/src/email.rs exists), so today no account has one. Either add that screen, or a web page that deletes an account after signing in with the password, before relying on this path.]
- We cannot delete an account for someone we cannot tie to it, such as a request from another email address that only gives a username. Otherwise anyone could delete anyone's account. We hold no other details about you (no name, phone number or address) that we could check instead.

## What is deleted from the server
- Your account, username, password check and keys, and every signed-in device.
- Your profile, its photos, and your medals.
- The locked backups of your activities, routes and strength items.
- Your posts, comments, photos and videos, messages you sent, cheers, follows, follow requests and blocks.
- Your segment times, challenge entries, public routes, events and replies to events, live shares, passkeys, push tokens and email address.
- Your notifications, and other people's cheers and comments on your posts.
- The moderation records about your account: warnings ("strikes"), your standing as a reporter, and your appeals.
- Your username is free for someone else to take.

## What carries on, without your name
- Clubs and group chats you started go on for their other members.
- Public segments you drew, and challenges you made, stay for others to use, with your name removed.
- Copies already on other people's phones (a message they received, a post they saw) stay on their phones, as with any message. The servers can no longer read or send them.

## What is kept, and why
- **The ledger entry.** Waypoint keeps a public record of account keys, so that no server can quietly swap someone's keys and read their messages. Your entries hold a random account number, your public keys, a scrambled stand-in for your username (never the username itself) and the day of each change. They stay, with a "deleted" line added, because a record that could be edited would prove nothing. Nothing in them is your content.
- **Signed decisions to hide or show an item.** They name the item, not you, and stay so no server can quietly undo one.
- **Reports.** Reports you made stay, with your name removed, so a decision already made can still be counted again if it is appealed. Reports about your items are settled after at most 90 days (longer only while a child-safety hold runs); anything the reporter chose to show us is erased then. The rest of the report stays for [OWNER: proposed 12 months, which is what the server does today] after that, and the moderation log for [OWNER: proposed 24 months, which is what the server does today]; then they are deleted.
- **Evidence of child sexual abuse.** If at least three independent members reported an item of yours as child sexual abuse, it is moved to a sealed store and kept for one year, or longer if the law or the authorities require, and then deleted. The server sends it to the authorities itself, and nobody opens it. If fewer reported it, the held copy is deleted when the 30-day hold ends. Deleting the account does not end a hold. [OWNER: the server sends the report only once the operator is registered with NCMEC (the code is built, ADR 0034, and off until then); do not publish this line before the registration.]
- **Backups.** The server's daily copies are replaced as they age: the copy on the server computer within 14 days, and the locked off-site copy within 30 days. Until then your data sits in them, unused. If a backup ever has to be restored, the server deletes your account from it again; for this it keeps your random account number, and nothing else about you, for 32 days. If the server computer itself were lost, a deletion made in the last day or so before the loss might not be known: if your account came back, delete it again. [OWNER: confirm whether off-site backups are on.]
- **Your invite code.** If you joined with one, the code stays used, without your name.

## Your phone
Deleting the account does not touch the copy on your phone. To remove that too, use **You, Settings, Delete data on this phone**, or uninstall the app. Workouts Waypoint saved to Health Connect stay there until you delete them in Health Connect.

## More
See the [privacy policy](privacy.md) for what the server holds and for how long.
