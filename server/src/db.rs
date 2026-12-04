//! The server's database. It holds only what the protocol needs: account names, OPAQUE password
//! files (which cannot be used to recover a password without a guess per attempt), sessions and
//! the encrypted key bundle. Never a password, a key, or any activity content in the clear.

use rusqlite::{params, Connection, OptionalExtension};
use std::path::Path;

pub struct Db(pub(crate) Connection);

impl Db {
    /// The connection itself, for the host's tools and the tests that look at what is stored.
    pub fn conn(&self) -> &Connection {
        &self.0
    }
}

pub struct Account {
    pub account_id: String,
    pub password_file: Vec<u8>,
}

pub struct Session {
    pub account_id: String,
    pub username: String,
    /// When this session's login happened, for actions that need a fresh login.
    pub created_ms: i64,
    /// How the session was made: "password", "passkey", "pairing" or "device" (a device key).
    /// Empty for sessions from before this was recorded.
    pub via: String,
    /// The fingerprint of the device key (in the ledger) this session belongs to, once known.
    pub device: Option<Vec<u8>>,
}

/// What a recovery needs: the account and its recovery bundle and check value.
pub struct Recovery {
    pub account_id: String,
    pub bundle: Vec<u8>,
    pub check: Vec<u8>,
}

/// Columns added after the first version, with how to add them to an older database.
const ADDED_COLUMNS: [(&str, &str); 3] = [
    (
        "suspended",
        "ALTER TABLE accounts ADD COLUMN suspended INTEGER NOT NULL DEFAULT 0",
    ),
    (
        "recovery_bundle",
        "ALTER TABLE accounts ADD COLUMN recovery_bundle BLOB",
    ),
    (
        "recovery_check",
        "ALTER TABLE accounts ADD COLUMN recovery_check BLOB",
    ),
];

/// Blob columns added for signed headers (layout 10, plan-d2.md D2.1): the item's counter from
/// its signed header (0: made before signatures), and a deletion's signed header.
const BLOB_COLUMNS: [(&str, &str); 3] = [
    (
        "counter",
        "ALTER TABLE blobs ADD COLUMN counter INTEGER NOT NULL DEFAULT 0",
    ),
    ("tombstone", "ALTER TABLE blobs ADD COLUMN tombstone BLOB"),
    // Taken back when the member stopped backing up health data (blobs.rs, `health_backup`):
    // emptied and left out of the listing, so no phone deletes its own copy; only the counter
    // stays, so an old version cannot be sent again.
    (
        "withdrawn",
        "ALTER TABLE blobs ADD COLUMN withdrawn INTEGER NOT NULL DEFAULT 0",
    ),
];

/// Owner signatures (layout 10, plan-d2.md D2.2): (table, column, how to add it). Null for what
/// was made before signatures.
const OWNER_SIGNATURE_COLUMNS: [(&str, &str, &str); 5] = [
    (
        "segments",
        "signature",
        "ALTER TABLE segments ADD COLUMN signature BLOB",
    ),
    (
        "public_routes",
        "signature",
        "ALTER TABLE public_routes ADD COLUMN signature BLOB",
    ),
    (
        "challenges",
        "signature",
        "ALTER TABLE challenges ADD COLUMN signature BLOB",
    ),
    (
        "events",
        "signature",
        "ALTER TABLE events ADD COLUMN signature BLOB",
    ),
    (
        "events",
        "signed_by",
        "ALTER TABLE events ADD COLUMN signed_by TEXT",
    ),
];

/// Session columns added for the device list, and (layout 9) for device keys.
const SESSION_COLUMNS: [(&str, &str); 4] = [
    (
        "via",
        "ALTER TABLE sessions ADD COLUMN via TEXT NOT NULL DEFAULT ''",
    ),
    (
        "device_fp",
        "ALTER TABLE sessions ADD COLUMN device_fp BLOB",
    ),
    (
        "device_name",
        "ALTER TABLE sessions ADD COLUMN device_name TEXT NOT NULL DEFAULT ''",
    ),
    (
        "last_seen_ms",
        "ALTER TABLE sessions ADD COLUMN last_seen_ms INTEGER NOT NULL DEFAULT 0",
    ),
];

/// Conversation member columns added later: how far a member deleted the chat for themselves
/// (messages up to it are never served to them again).
const CONV_MEMBER_COLUMNS: [(&str, &str); 3] = [
    (
        "cleared_seq",
        "ALTER TABLE conv_members ADD COLUMN cleared_seq INTEGER NOT NULL DEFAULT 0",
    ),
    // 0: a chat request this member has not accepted yet (plan-d4-follows.md: the server no
    // longer knows who follows whom, so the member's phone decides).
    (
        "accepted",
        "ALTER TABLE conv_members ADD COLUMN accepted INTEGER NOT NULL DEFAULT 1",
    ),
    // Who brought this member in (the one who started the chat, or the admin who added them),
    // so the member's phone decides on a request by who asked, not by who else is in it.
    (
        "invited_by",
        "ALTER TABLE conv_members ADD COLUMN invited_by TEXT NOT NULL DEFAULT ''",
    ),
];

/// Profile columns added later: the sealed bio of a private profile (security audit H1).
const PROFILE_COLUMNS: [(&str, &str); 12] = [
    (
        "bio_sealed",
        "ALTER TABLE profiles ADD COLUMN bio_sealed BLOB",
    ),
    // The owner's own counts, from the follow list on their phone (plan-d4-follows.md): the
    // server no longer knows who follows whom, so it shows what the owner reports.
    (
        "followers_shown",
        "ALTER TABLE profiles ADD COLUMN followers_shown INTEGER",
    ),
    (
        "following_shown",
        "ALTER TABLE profiles ADD COLUMN following_shown INTEGER",
    ),
    (
        "requests_shown",
        "ALTER TABLE profiles ADD COLUMN requests_shown INTEGER",
    ),
    // A private profile's photos and bio for its approved followers, sealed on the owner's
    // phone with the follower key of this epoch (0: a plain public photo, or none).
    (
        "avatar_epoch",
        "ALTER TABLE profiles ADD COLUMN avatar_epoch INTEGER NOT NULL DEFAULT 0",
    ),
    (
        "cover_epoch",
        "ALTER TABLE profiles ADD COLUMN cover_epoch INTEGER NOT NULL DEFAULT 0",
    ),
    (
        "bio_locked",
        "ALTER TABLE profiles ADD COLUMN bio_locked BLOB",
    ),
    (
        "bio_locked_epoch",
        "ALTER TABLE profiles ADD COLUMN bio_locked_epoch INTEGER NOT NULL DEFAULT 0",
    ),
    // Medals the owner chose to show (phase F1): plain JSON on a public profile, sealed for the
    // approved followers on a private one. None unless the owner turns one on.
    (
        "medals_shown",
        "ALTER TABLE profiles ADD COLUMN medals_shown TEXT",
    ),
    (
        "medals_locked",
        "ALTER TABLE profiles ADD COLUMN medals_locked BLOB",
    ),
    (
        "medals_locked_epoch",
        "ALTER TABLE profiles ADD COLUMN medals_locked_epoch INTEGER NOT NULL DEFAULT 0",
    ),
    // The one club shown beside the name (phase F1), off unless the owner turns it on. Shown only
    // while the profile and the club are public and the owner is still an active member.
    (
        "badge_club",
        "ALTER TABLE profiles ADD COLUMN badge_club TEXT",
    ),
];

/// Challenge columns added later: the title of a private club's challenge, sealed with the club
/// key (security audit M6).
const CHALLENGE_COLUMNS: [(&str, &str); 2] = [
    (
        "title_sealed",
        "ALTER TABLE challenges ADD COLUMN title_sealed BLOB",
    ),
    (
        "title_epoch",
        "ALTER TABLE challenges ADD COLUMN title_epoch INTEGER NOT NULL DEFAULT 0",
    ),
];

/// Club columns added later: a private club's name and description, sealed with the club key
/// (security audit H2).
const CLUB_COLUMNS: [(&str, &str); 2] = [
    (
        "info_sealed",
        "ALTER TABLE clubs ADD COLUMN info_sealed BLOB",
    ),
    (
        "info_epoch",
        "ALTER TABLE clubs ADD COLUMN info_epoch INTEGER NOT NULL DEFAULT 0",
    ),
];

/// Report columns added later: the reason as a code, and the weight the report was counted at
/// (moderation.rs, ADR 0028). An older report has neither: `other`, and not counted.
const REPORT_COLUMNS: [(&str, &str); 7] = [
    (
        "code",
        "ALTER TABLE reports ADD COLUMN code TEXT NOT NULL DEFAULT 'other'",
    ),
    ("weight", "ALTER TABLE reports ADD COLUMN weight REAL"),
    // The reporter's phone check agreed (1) or not (0); none when it did not run (moderation.rs).
    (
        "phone_check",
        "ALTER TABLE reports ADD COLUMN phone_check INTEGER",
    ),
    // A child-safety report from a member who qualified for the fast path when they made it
    // (moderation.rs `child_qualifies`): only these count toward keeping a hold.
    (
        "child_ok",
        "ALTER TABLE reports ADD COLUMN child_ok INTEGER NOT NULL DEFAULT 0",
    ),
    // When the report settled (moderation.rs `settle`): from then on it keeps only its item,
    // code, weight and time; who made it, and anything they revealed, are gone.
    (
        "settled_ms",
        "ALTER TABLE reports ADD COLUMN settled_ms INTEGER",
    ),
    // The reporter was given credit (an upheld report) when the item was hidden, so taking it
    // back on appeal takes back exactly that (moderation.rs `credit`).
    (
        "credited",
        "ALTER TABLE reports ADD COLUMN credited INTEGER NOT NULL DEFAULT 0",
    ),
    // Whose the reported item was when it was reported: a message's sender (moderation.rs
    // `judge_messages`), so the report still counts after both sides clear the chat (full
    // review 2026-11-17). Node-local like the rest of the report.
    (
        "target_owner",
        "ALTER TABLE reports ADD COLUMN target_owner TEXT",
    ),
];

/// Child-safety hold columns added later: whose the held item was, so the hold can still be
/// confirmed after its owner deletes the account (full review 2026-11-17). No reference to
/// accounts: it outlives the account, like the evidence.
/// Whether a profile's copy can be read as it is, settled when it is copied (NULL: not recorded).
const HELD_EVIDENCE_COLUMNS: [(&str, &str); 1] = [(
    "readable",
    "ALTER TABLE held_evidence ADD COLUMN readable INTEGER",
)];

const CHILD_HOLD_COLUMNS: [(&str, &str); 1] = [(
    "owner_id",
    "ALTER TABLE child_holds ADD COLUMN owner_id TEXT",
)];

/// Moderation item columns added later (moderation.rs).
/// Notification columns added later: on a moderation notice, the rule that decided it and how
/// (moderation.rs `notify_decision`; EU DSA articles 16(5) and 17).
const NOTIFICATION_COLUMNS: [(&str, &str); 2] = [
    ("rule", "ALTER TABLE notifications ADD COLUMN rule TEXT"),
    (
        "decided",
        "ALTER TABLE notifications ADD COLUMN decided TEXT",
    ),
];

const MOD_ITEM_COLUMNS: [(&str, &str); 3] = [
    // The rule the reports that hid it mostly gave (a reason code), told to its owner.
    ("rule", "ALTER TABLE mod_items ADD COLUMN rule TEXT"),
    // When its new reports are next weighed and acted on: a random moment within the hour after
    // a report, so the time of a blur or hide does not point to who reported (safety review L2).
    ("due_ms", "ALTER TABLE mod_items ADD COLUMN due_ms INTEGER"),
    // How it was decided: "reports" (weighted member reports) or "hold" (a child-safety hold
    // that lapsed); "notice" is kept for the website notices still to come.
    ("decided", "ALTER TABLE mod_items ADD COLUMN decided TEXT"),
];

/// One signed-in device.
pub struct Device {
    /// The first 16 bytes of the session token's hash, in hex. Not a secret: the token cannot be
    /// found from it.
    pub id: String,
    pub name: String,
    pub created_ms: i64,
    pub last_seen_ms: i64,
    /// The device key's fingerprint this session belongs to, when known (ledger.rs).
    pub device_fp: Option<Vec<u8>>,
}

/// The layout version this server writes. Raise it with every change to the tables, and add
/// the upgrade step to `Db::open`.
pub const SCHEMA_VERSION: i64 = 13;

const SCHEMA: &str = "
PRAGMA secure_delete = ON;
PRAGMA journal_mode = WAL;
PRAGMA foreign_keys = ON;
CREATE TABLE IF NOT EXISTS accounts (
    account_id    TEXT PRIMARY KEY,
    username      TEXT NOT NULL UNIQUE,
    password_file BLOB NOT NULL,
    kdf_version   INTEGER NOT NULL,
    key_bundle    BLOB,
    created_ms    INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS sessions (
    token_hash BLOB PRIMARY KEY,
    account_id TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    created_ms INTEGER NOT NULL,
    expires_ms INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS sessions_expiry ON sessions(expires_ms);
CREATE TABLE IF NOT EXISTS blobs (
    account_id  TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    blob_id     TEXT NOT NULL,
    kind        TEXT NOT NULL,
    seq         INTEGER NOT NULL,
    wrapped_key BLOB NOT NULL,
    body        BLOB NOT NULL,
    size        INTEGER NOT NULL,
    deleted     INTEGER NOT NULL DEFAULT 0,
    updated_ms  INTEGER NOT NULL,
    PRIMARY KEY (account_id, blob_id)
);
-- Accounts whose member said no to backing up health data (activities and their details), or
-- took it back (blobs.rs, `health_backup`). No row: never said no.
CREATE TABLE IF NOT EXISTS health_backup_off (
    account_id TEXT PRIMARY KEY REFERENCES accounts(account_id) ON DELETE CASCADE,
    since_ms   INTEGER NOT NULL
);
-- How many times the member has said no to backing up health data (each no empties the stored
-- health items). Sent with the listing, so a phone that was away while another said no and then
-- yes knows to send its copies again (review of 306d78d, 3). No row: never said no.
CREATE TABLE IF NOT EXISTS health_backup_cycles (
    account_id TEXT PRIMARY KEY REFERENCES accounts(account_id) ON DELETE CASCADE,
    cycles     INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS profiles (
    account_id   TEXT PRIMARY KEY REFERENCES accounts(account_id) ON DELETE CASCADE,
    display_name TEXT NOT NULL DEFAULT '',
    bio          TEXT NOT NULL DEFAULT '',
    is_public    INTEGER NOT NULL DEFAULT 0,
    findable     INTEGER NOT NULL DEFAULT 0,
    avatar       BLOB,
    cover        BLOB,
    photo_rev    INTEGER NOT NULL DEFAULT 0,
    updated_ms   INTEGER NOT NULL DEFAULT 0,
    bio_sealed   BLOB
);
CREATE TABLE IF NOT EXISTS follows (
    follower_id TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    followee_id TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    accepted    INTEGER NOT NULL,
    created_ms  INTEGER NOT NULL,
    PRIMARY KEY (follower_id, followee_id)
);
CREATE INDEX IF NOT EXISTS follows_followee ON follows(followee_id, accepted);
CREATE TABLE IF NOT EXISTS identities (
    account_id TEXT PRIMARY KEY REFERENCES accounts(account_id) ON DELETE CASCADE,
    public     BLOB NOT NULL,
    claim      BLOB NOT NULL,
    sealed     BLOB NOT NULL,
    created_ms INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS group_scopes (
    scope          TEXT PRIMARY KEY,
    -- Who started the scope. Kept when they leave: a conversation or club goes on without its
    -- founder. An account's own followers scope is removed with the account (delete_account).
    owner_id       TEXT REFERENCES accounts(account_id) ON DELETE SET NULL,
    epoch          INTEGER NOT NULL,
    needs_rotation INTEGER NOT NULL DEFAULT 0,
    updated_ms     INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS group_keys (
    scope      TEXT NOT NULL REFERENCES group_scopes(scope) ON DELETE CASCADE,
    epoch      INTEGER NOT NULL,
    member_id  TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    envelope   BLOB NOT NULL,
    created_ms INTEGER NOT NULL,
    sealed_by  TEXT REFERENCES accounts(account_id) ON DELETE SET NULL,
    PRIMARY KEY (scope, epoch, member_id)
);
CREATE INDEX IF NOT EXISTS group_keys_member ON group_keys(member_id, scope);
CREATE TABLE IF NOT EXISTS posts (
    post_id    TEXT PRIMARY KEY,
    owner_id   TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    kind       TEXT NOT NULL,
    audience   TEXT NOT NULL,
    epoch      INTEGER NOT NULL DEFAULT 0,
    body       BLOB NOT NULL,
    signature  BLOB NOT NULL,
    created_ms INTEGER NOT NULL,
    updated_ms INTEGER NOT NULL,
    hidden     INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS posts_owner ON posts(owner_id, created_ms);
CREATE INDEX IF NOT EXISTS posts_time ON posts(created_ms);
CREATE TABLE IF NOT EXISTS media (
    media_id   TEXT PRIMARY KEY,
    owner_id   TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    post_id    TEXT NOT NULL,
    bytes      BLOB NOT NULL,
    size       INTEGER NOT NULL,
    created_ms INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS media_post ON media(post_id);
CREATE TABLE IF NOT EXISTS cheers (
    post_id    TEXT NOT NULL REFERENCES posts(post_id) ON DELETE CASCADE,
    account_id TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    created_ms INTEGER NOT NULL,
    PRIMARY KEY (post_id, account_id)
);
CREATE TABLE IF NOT EXISTS comments (
    comment_id TEXT PRIMARY KEY,
    post_id    TEXT NOT NULL REFERENCES posts(post_id) ON DELETE CASCADE,
    author_id  TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    epoch      INTEGER NOT NULL DEFAULT 0,
    body       BLOB NOT NULL,
    signature  BLOB NOT NULL,
    created_ms INTEGER NOT NULL,
    hidden     INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS comments_post ON comments(post_id, created_ms);
CREATE TABLE IF NOT EXISTS notifications (
    id         INTEGER PRIMARY KEY AUTOINCREMENT,
    account_id TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    kind       TEXT NOT NULL,
    actor_id   TEXT REFERENCES accounts(account_id) ON DELETE CASCADE,
    target     TEXT NOT NULL DEFAULT '',
    created_ms INTEGER NOT NULL,
    read       INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS notifications_account ON notifications(account_id, id);
-- Mutes are kept on the phone only (plan-d4.md, D4.1): muting is about your own Feed. An older
-- server's table, which no app ever filled, goes.
DROP TABLE IF EXISTS mutes;
CREATE TABLE IF NOT EXISTS clubs (
    club_id     TEXT PRIMARY KEY,
    public_key  BLOB NOT NULL,
    name        TEXT NOT NULL,
    description TEXT NOT NULL DEFAULT '',
    is_public   INTEGER NOT NULL,
    join_policy TEXT NOT NULL,
    anchor      TEXT NOT NULL DEFAULT '',
    created_ms  INTEGER NOT NULL,
    updated_ms  INTEGER NOT NULL,
    hidden      INTEGER NOT NULL DEFAULT 0,
    info_sealed BLOB,
    info_epoch  INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS club_members (
    club_id    TEXT NOT NULL REFERENCES clubs(club_id) ON DELETE CASCADE,
    account_id TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    role       TEXT NOT NULL,
    status     TEXT NOT NULL,
    since_ms   INTEGER NOT NULL,
    PRIMARY KEY (club_id, account_id)
);
CREATE INDEX IF NOT EXISTS club_members_account ON club_members(account_id);
CREATE TABLE IF NOT EXISTS events (
    event_id   TEXT PRIMARY KEY,
    owner_id   TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    club_id    TEXT REFERENCES clubs(club_id) ON DELETE CASCADE,
    audience   TEXT NOT NULL,
    epoch      INTEGER NOT NULL DEFAULT 0,
    body       BLOB NOT NULL,
    starts_ms  INTEGER NOT NULL,
    ends_ms    INTEGER NOT NULL,
    created_ms INTEGER NOT NULL,
    hidden     INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS events_club ON events(club_id, starts_ms);
CREATE TABLE IF NOT EXISTS rsvps (
    event_id   TEXT NOT NULL REFERENCES events(event_id) ON DELETE CASCADE,
    account_id TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    status     TEXT NOT NULL,
    updated_ms INTEGER NOT NULL,
    PRIMARY KEY (event_id, account_id)
);
CREATE TABLE IF NOT EXISTS conversations (
    conv_id    TEXT PRIMARY KEY,
    kind       TEXT NOT NULL,
    created_by TEXT REFERENCES accounts(account_id) ON DELETE SET NULL,
    created_ms INTEGER NOT NULL,
    next_seq   INTEGER NOT NULL DEFAULT 1
);
CREATE TABLE IF NOT EXISTS conv_members (
    conv_id    TEXT NOT NULL REFERENCES conversations(conv_id) ON DELETE CASCADE,
    account_id TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    role       TEXT NOT NULL,
    joined_ms  INTEGER NOT NULL,
    muted      INTEGER NOT NULL DEFAULT 0,
    receipts   INTEGER NOT NULL DEFAULT 1,
    read_seq   INTEGER NOT NULL DEFAULT 0,
    cleared_seq INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (conv_id, account_id)
);
CREATE INDEX IF NOT EXISTS conv_members_account ON conv_members(account_id);
CREATE TABLE IF NOT EXISTS messages (
    conv_id    TEXT NOT NULL REFERENCES conversations(conv_id) ON DELETE CASCADE,
    seq        INTEGER NOT NULL,
    message_id TEXT NOT NULL UNIQUE,
    sender_id  TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    epoch      INTEGER NOT NULL,
    body       BLOB NOT NULL,
    signature  BLOB NOT NULL,
    created_ms INTEGER NOT NULL,
    PRIMARY KEY (conv_id, seq)
);
CREATE TABLE IF NOT EXISTS segments (
    segment_id TEXT PRIMARY KEY,
    owner_id   TEXT REFERENCES accounts(account_id) ON DELETE SET NULL,
    name       TEXT NOT NULL,
    sport      TEXT NOT NULL,
    geometry   TEXT NOT NULL,
    distance_m REAL NOT NULL,
    min_lat REAL NOT NULL, min_lon REAL NOT NULL, max_lat REAL NOT NULL, max_lon REAL NOT NULL,
    created_ms INTEGER NOT NULL,
    hidden     INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS segments_box ON segments(min_lat, max_lat, min_lon, max_lon);
CREATE TABLE IF NOT EXISTS efforts (
    effort_id    TEXT PRIMARY KEY,
    segment_id   TEXT NOT NULL REFERENCES segments(segment_id) ON DELETE CASCADE,
    account_id   TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    elapsed_ms   INTEGER NOT NULL,
    day          TEXT NOT NULL,
    display_name TEXT NOT NULL,
    signature    BLOB NOT NULL,
    created_ms   INTEGER NOT NULL,
    hidden       INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS efforts_segment ON efforts(segment_id, elapsed_ms);
-- No longer written (2026-12-03: segment times are reported like everything else). Kept for the
-- rows older servers hold, which the copy of what the server holds still lists.
CREATE TABLE IF NOT EXISTS effort_flags (
    effort_id  TEXT NOT NULL REFERENCES efforts(effort_id) ON DELETE CASCADE,
    account_id TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    PRIMARY KEY (effort_id, account_id)
);
CREATE TABLE IF NOT EXISTS public_routes (
    route_id   TEXT PRIMARY KEY,
    owner_id   TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    name       TEXT NOT NULL,
    sport      TEXT NOT NULL,
    body       BLOB NOT NULL,
    distance_m REAL NOT NULL,
    min_lat REAL NOT NULL, min_lon REAL NOT NULL, max_lat REAL NOT NULL, max_lon REAL NOT NULL,
    created_ms INTEGER NOT NULL,
    hidden     INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS public_routes_box ON public_routes(min_lat, max_lat, min_lon, max_lon);
CREATE TABLE IF NOT EXISTS challenges (
    challenge_id TEXT PRIMARY KEY,
    owner_id     TEXT REFERENCES accounts(account_id) ON DELETE SET NULL,
    club_id      TEXT REFERENCES clubs(club_id) ON DELETE CASCADE,
    title        TEXT NOT NULL,
    kind         TEXT NOT NULL,
    sport        TEXT NOT NULL DEFAULT '',
    target       INTEGER NOT NULL,
    starts_ms    INTEGER NOT NULL,
    ends_ms      INTEGER NOT NULL,
    created_ms   INTEGER NOT NULL,
    hidden       INTEGER NOT NULL DEFAULT 0,
    title_sealed BLOB,
    title_epoch  INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS challenge_entries (
    challenge_id TEXT NOT NULL REFERENCES challenges(challenge_id) ON DELETE CASCADE,
    account_id   TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    display_name TEXT NOT NULL,
    value        INTEGER NOT NULL,
    updated_ms   INTEGER NOT NULL,
    signature    BLOB NOT NULL,
    PRIMARY KEY (challenge_id, account_id)
);
CREATE TABLE IF NOT EXISTS push_targets (
    target_id  TEXT PRIMARY KEY,
    account_id TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    token_hash BLOB REFERENCES sessions(token_hash) ON DELETE CASCADE,
    kind       TEXT NOT NULL,
    endpoint   TEXT NOT NULL,
    created_ms INTEGER NOT NULL,
    failures   INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS push_targets_account ON push_targets(account_id);
CREATE TABLE IF NOT EXISTS account_email (
    account_id      TEXT PRIMARY KEY REFERENCES accounts(account_id) ON DELETE CASCADE,
    email           TEXT NOT NULL,
    verified        INTEGER NOT NULL DEFAULT 0,
    code_hash       BLOB,
    code_expires_ms INTEGER NOT NULL DEFAULT 0,
    attempts        INTEGER NOT NULL DEFAULT 0,
    sends           INTEGER NOT NULL DEFAULT 0,
    window_ms       INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS reports (
    report_id   TEXT PRIMARY KEY,
    reporter_id TEXT REFERENCES accounts(account_id) ON DELETE SET NULL,
    target_kind TEXT NOT NULL,
    target_id   TEXT NOT NULL,
    reason      TEXT NOT NULL,
    revealed    BLOB,
    created_ms  INTEGER NOT NULL,
    status      TEXT NOT NULL DEFAULT 'open'
);
-- Moderation (moderation.rs, ADR 0028): each item's score and state, strikes, how each
-- reporter's reports turned out, appeals, and a log of every automatic action for the owner.
CREATE TABLE IF NOT EXISTS mod_items (
    kind       TEXT NOT NULL,
    item_id    TEXT NOT NULL,
    owner_id   TEXT REFERENCES accounts(account_id) ON DELETE CASCADE,
    score      REAL NOT NULL DEFAULT 0,
    state      TEXT NOT NULL DEFAULT 'none',
    child_hold INTEGER NOT NULL DEFAULT 0,
    updated_ms INTEGER NOT NULL,
    PRIMARY KEY (kind, item_id)
);
CREATE INDEX IF NOT EXISTS mod_items_owner ON mod_items(owner_id);
CREATE TABLE IF NOT EXISTS strikes (
    strike_id  INTEGER PRIMARY KEY,
    account_id TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    kind       TEXT NOT NULL,
    item_id    TEXT NOT NULL,
    given_ms   INTEGER NOT NULL,
    cleared    INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS strikes_account ON strikes(account_id, given_ms);
CREATE TABLE IF NOT EXISTS reporter_stats (
    account_id TEXT PRIMARY KEY REFERENCES accounts(account_id) ON DELETE CASCADE,
    upheld     INTEGER NOT NULL DEFAULT 0,
    overturned INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS appeals (
    kind       TEXT NOT NULL,
    item_id    TEXT NOT NULL,
    account_id TEXT REFERENCES accounts(account_id) ON DELETE CASCADE,
    made_ms    INTEGER NOT NULL,
    outcome    TEXT NOT NULL DEFAULT 'open',
    PRIMARY KEY (kind, item_id)
);
-- Child-safety holds (moderation.rs): who started each, until when it holds unless three
-- independent members agree, and how it ended (held, confirmed, lapsed, or closed: a confirmed
-- hold ends a year after confirmation, open question 52). A lapsed hold counts
-- nothing against the poster; it is kept only to limit the reporter's fast path.
CREATE TABLE IF NOT EXISTS child_holds (
    hold_id     INTEGER PRIMARY KEY,
    kind        TEXT NOT NULL,
    item_id     TEXT NOT NULL,
    reporter_id TEXT REFERENCES accounts(account_id) ON DELETE SET NULL,
    started_ms  INTEGER NOT NULL,
    until_ms    INTEGER,
    outcome     TEXT NOT NULL DEFAULT 'held',
    ended_ms    INTEGER
);
CREATE INDEX IF NOT EXISTS child_holds_item ON child_holds(kind, item_id);
CREATE INDEX IF NOT EXISTS child_holds_reporter ON child_holds(reporter_id, started_ms);
-- The evidence store: held items copied out, sealed as they were, before what they belonged to
-- is deleted (moderation.rs `keep_held_comments`, `keep_held_of_account`). A held comment when
-- its post's owner deletes the post (safety review L6), and every held post (with its photos in
-- `held_media`) and comment when an account is deleted (compliance review 2.5), so deleting
-- cannot destroy what a child-safety hold keeps. Nobody reads it (ADR 0029). Removed when its
-- hold lapses; with a confirmed hold, kept for a year (18 U.S.C. 2258A(h)) and then purged.
CREATE TABLE IF NOT EXISTS held_evidence (
    kind       TEXT NOT NULL,
    item_id    TEXT NOT NULL,
    post_id    TEXT NOT NULL,
    author_id  TEXT NOT NULL,
    epoch      INTEGER NOT NULL,
    body       BLOB NOT NULL,
    signature  BLOB NOT NULL,
    created_ms INTEGER NOT NULL,
    copied_ms  INTEGER NOT NULL,
    PRIMARY KEY (kind, item_id)
);
-- Fingerprints of public photos hidden after reports (photo_marks.rs, safety review L5): 64
-- bits each, which cannot be turned back into the picture. A new public post with a photo this
-- close is blurred. Removed when the item is put back on appeal, and after a year.
CREATE TABLE IF NOT EXISTS photo_marks (
    mark     INTEGER NOT NULL,
    kind     TEXT NOT NULL,
    item_id  TEXT NOT NULL,
    made_ms  INTEGER NOT NULL,
    PRIMARY KEY (kind, item_id, mark)
);
-- Ids of photos and videos removed after their post was out. Such an id is never stored again:
-- viewers' phones keep their photo check by id, and a reported photo must not be swapped by
-- deleting it and sending other bytes under the same id (full review 2026-11-17). Kept a year.
CREATE TABLE IF NOT EXISTS media_spent (
    media_id TEXT PRIMARY KEY,
    spent_ms INTEGER NOT NULL
);
-- Photo fingerprint jobs waiting for the one worker (photo_marks.rs): 'mark' for a public post
-- hidden after reports, 'check' for a public post just stored. One row per post and job.
CREATE TABLE IF NOT EXISTS photo_work (
    job       TEXT NOT NULL,
    post_id   TEXT NOT NULL,
    queued_ms INTEGER NOT NULL,
    PRIMARY KEY (job, post_id)
);
-- The sealed photos of a 'mark' job, copied when the post was hidden (the post may be deleted
-- before the worker runs), and the photo ids already decoded for a check (each once).
CREATE TABLE IF NOT EXISTS photo_work_photos (
    post_id   TEXT NOT NULL,
    media_id  TEXT NOT NULL,
    media_key BLOB NOT NULL,
    sealed    BLOB NOT NULL,
    PRIMARY KEY (post_id, media_id)
);
-- Which hidden post's fingerprint blurred a post, so putting that post back unblurs it.
CREATE TABLE IF NOT EXISTS photo_match_blurs (
    post_id   TEXT NOT NULL,
    source_id TEXT NOT NULL,
    PRIMARY KEY (post_id, source_id)
);
CREATE TABLE IF NOT EXISTS photo_seen (
    media_id TEXT PRIMARY KEY,
    seen_ms  INTEGER NOT NULL
);
-- Child-safety cases to report to NCMEC (cybertip_cases.rs, ADR 0034): one per confirmed hold, the
-- kind and id of the item and how sending is going. No content, no names. Copied between a
-- cluster's nodes like the holds they come from, so a new primary knows what was already sent.
CREATE TABLE IF NOT EXISTS cybertip_cases (
    case_id    INTEGER PRIMARY KEY,
    kind       TEXT NOT NULL,
    item_id    TEXT NOT NULL,
    state      TEXT NOT NULL DEFAULT 'queued',
    attempts   INTEGER NOT NULL DEFAULT 0,
    attention  INTEGER NOT NULL DEFAULT 0,
    next_ms    INTEGER NOT NULL DEFAULT 0,
    last_error TEXT NOT NULL DEFAULT '',
    report_id  INTEGER,
    created_ms INTEGER NOT NULL,
    done_ms    INTEGER,
    UNIQUE (kind, item_id)
);
-- Storage pool (pool/store.rs, ADR 0035). Nodes that asked to hold locked copies, and what the
-- project decided about each.
CREATE TABLE IF NOT EXISTS pool_nodes (
    node_id    BLOB PRIMARY KEY,
    public_key BLOB NOT NULL,
    operator   TEXT NOT NULL,
    offered    INTEGER NOT NULL,
    state      TEXT NOT NULL DEFAULT 'pending',
    asked_ms   INTEGER NOT NULL,
    decided_ms INTEGER
);
-- A locked copy of the whole server backup being kept on storage nodes (pool/work.rs); its parts
-- are files in the data folder's pool/ folder. The name says when it was made; key_id says which
-- backup key locked it (the fingerprint of the recovery identity made from that key).
CREATE TABLE IF NOT EXISTS pool_backups (
    name    TEXT PRIMARY KEY,
    key_id  TEXT NOT NULL,
    parts   INTEGER NOT NULL,
    size    INTEGER NOT NULL,
    made_ms INTEGER NOT NULL
);
-- One part on one node: 'placing' until its first check passes, then 'held'. root and len describe
-- the bytes the node was given.
CREATE TABLE IF NOT EXISTS pool_copies (
    piece_id   TEXT PRIMARY KEY,
    name       TEXT NOT NULL,
    part       INTEGER NOT NULL,
    node_id    BLOB NOT NULL,
    root       BLOB,
    len        INTEGER,
    state      TEXT NOT NULL DEFAULT 'placing',
    placed_ms  INTEGER NOT NULL,
    checked_ms INTEGER,
    served     INTEGER NOT NULL DEFAULT 0,
    UNIQUE (name, part, node_id)
);
CREATE INDEX IF NOT EXISTS pool_copies_node ON pool_copies(node_id);
-- Each storage node's last request counter, last contact and free room. Node-local: it changes
-- every minute (cluster.rs NODE_LOCAL).
CREATE TABLE IF NOT EXISTS pool_seen (
    node_id BLOB PRIMARY KEY,
    counter INTEGER NOT NULL,
    seen_ms INTEGER NOT NULL,
    free    INTEGER NOT NULL DEFAULT 0
);
-- A copy a node must delete: kept until that node says it has. A node deletes nothing else.
CREATE TABLE IF NOT EXISTS pool_drops (
    piece_id TEXT PRIMARY KEY,
    node_id  BLOB NOT NULL,
    since_ms INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS pool_drops_node ON pool_drops(node_id);
CREATE TABLE IF NOT EXISTS held_media (
    media_id   TEXT PRIMARY KEY,
    post_id    TEXT NOT NULL,
    bytes      BLOB NOT NULL,
    size       INTEGER NOT NULL,
    created_ms INTEGER NOT NULL,
    copied_ms  INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS held_media_post ON held_media(post_id);
-- Who started each child-safety hold, kept apart from the hold itself so it stays on the node
-- that took the report (cluster.rs NODE_LOCAL) and is dropped 180 days after the hold ends
-- (moderation.rs `settle_due`). `child_holds.reporter_id` is no longer written.
CREATE TABLE IF NOT EXISTS hold_starters (
    hold_id     INTEGER PRIMARY KEY,
    reporter_id TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS hold_starters_reporter ON hold_starters(reporter_id);
-- Two reporters who reported the same item, once per item, with the time but not the item
-- (moderation.rs `note_co_reports`): three times in 90 days and they count as one reporter.
-- Node-local (cluster.rs), and dropped after 90 days.
CREATE TABLE IF NOT EXISTS co_reports (
    a     TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    b     TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    at_ms INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS co_reports_pair ON co_reports(a, b, at_ms);
-- A report of a message stops the reporter and its sender messaging each other (moderation.rs
-- `stop_messages`), until the reporter lifts it. Node-local (cluster.rs): it says who reported.
CREATE TABLE IF NOT EXISTS message_stops (
    reporter_id TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    sender_id   TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    created_ms  INTEGER NOT NULL,
    PRIMARY KEY (reporter_id, sender_id)
);
CREATE INDEX IF NOT EXISTS message_stops_sender ON message_stops(sender_id);
CREATE TABLE IF NOT EXISTS mod_log (
    id      INTEGER PRIMARY KEY,
    at_ms   INTEGER NOT NULL,
    kind    TEXT NOT NULL,
    item_id TEXT NOT NULL,
    action  TEXT NOT NULL,
    why     TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS mod_log_item ON mod_log(kind, item_id);
CREATE INDEX IF NOT EXISTS reports_target ON reports(target_kind, target_id);
-- What one account did lately (young.rs counts these for new accounts).
CREATE INDEX IF NOT EXISTS posts_owner_time ON posts(owner_id, created_ms);
CREATE INDEX IF NOT EXISTS comments_author_time ON comments(author_id, created_ms);
CREATE INDEX IF NOT EXISTS cheers_account_time ON cheers(account_id, created_ms);
CREATE INDEX IF NOT EXISTS follows_follower_time ON follows(follower_id, created_ms);
CREATE INDEX IF NOT EXISTS conversations_creator_time ON conversations(created_by, created_ms);
CREATE INDEX IF NOT EXISTS messages_sender_time ON messages(sender_id, created_ms);
CREATE INDEX IF NOT EXISTS notifications_actor_time ON notifications(actor_id, created_ms);
CREATE TABLE IF NOT EXISTS invites (
    code_hash  BLOB PRIMARY KEY,
    created_ms INTEGER NOT NULL,
    expires_ms INTEGER NOT NULL,
    used_by    TEXT REFERENCES accounts(account_id) ON DELETE SET NULL,
    used_ms    INTEGER
);
CREATE TABLE IF NOT EXISTS blocks (
    blocker_id TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    blocked_id TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    created_ms INTEGER NOT NULL,
    PRIMARY KEY (blocker_id, blocked_id)
);
CREATE TABLE IF NOT EXISTS live_shares (
    share_id   TEXT PRIMARY KEY,
    owner_id   TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    created_ms INTEGER NOT NULL,
    last_ms    INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS live_shares_last ON live_shares(last_ms);
CREATE TABLE IF NOT EXISTS live_viewers (
    share_id  TEXT NOT NULL REFERENCES live_shares(share_id) ON DELETE CASCADE,
    viewer_id TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    envelope  BLOB NOT NULL,
    PRIMARY KEY (share_id, viewer_id)
);
CREATE INDEX IF NOT EXISTS live_viewers_viewer ON live_viewers(viewer_id);
CREATE TABLE IF NOT EXISTS live_updates (
    share_id TEXT NOT NULL REFERENCES live_shares(share_id) ON DELETE CASCADE,
    seq      INTEGER NOT NULL,
    body     BLOB NOT NULL,
    time_ms  INTEGER NOT NULL,
    PRIMARY KEY (share_id, seq)
);
CREATE TABLE IF NOT EXISTS passkeys (
    credential_id TEXT PRIMARY KEY,
    account_id    TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    public_key    BLOB NOT NULL,
    alg           INTEGER NOT NULL,
    sign_count    INTEGER NOT NULL,
    bundle        BLOB NOT NULL,
    name          TEXT NOT NULL,
    created_ms    INTEGER NOT NULL,
    last_used_ms  INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS passkeys_account ON passkeys(account_id);
-- The ledger (server/src/ledger.rs). Append-only and public by design; no username is stored.
-- No foreign keys: deleting an account adds a Delete entry, it never removes history.
CREATE TABLE IF NOT EXISTS ledger_entries (
    idx        INTEGER PRIMARY KEY,
    account_id TEXT NOT NULL,
    day        INTEGER NOT NULL,
    leaf       BLOB NOT NULL,
    entry      BLOB NOT NULL
);
CREATE INDEX IF NOT EXISTS ledger_entries_account ON ledger_entries(account_id, idx);
CREATE TABLE IF NOT EXISTS ledger_state (
    account_id TEXT PRIMARY KEY,
    state      BLOB NOT NULL
);
CREATE TABLE IF NOT EXISTS ledger_labels (
    label      BLOB PRIMARY KEY,
    account_id TEXT NOT NULL UNIQUE
);
CREATE TABLE IF NOT EXISTS ledger_heads (
    size    INTEGER PRIMARY KEY,
    time_ms INTEGER NOT NULL,
    signed  BLOB NOT NULL
);
-- The account's devices that may sign in with their device key on this node. A device enters
-- with its ledger entry; a password change or recovery takes out all but the caller's, until
-- each signs in with the password again (device_login::trust). No times are kept.
-- Versions and signed deletions of posts, comments, efforts, routes, segments and events
-- (versions.rs, plan-d2.md D2.3): one row per item, kept after the item goes. No times.
CREATE TABLE IF NOT EXISTS item_versions (
    kind     TEXT NOT NULL,
    item_id  TEXT NOT NULL,
    owner_id TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    version  INTEGER NOT NULL,
    stamp    BLOB,
    deleted  INTEGER NOT NULL DEFAULT 0,
    deletion BLOB,
    PRIMARY KEY (kind, item_id)
);
-- Moderation verdicts (safety.rs, plan-d2.md D2.4): the latest signed hide or show per item.
CREATE TABLE IF NOT EXISTS verdicts (
    kind      TEXT NOT NULL,
    item_id   TEXT NOT NULL,
    hidden    INTEGER NOT NULL,
    version   INTEGER NOT NULL,
    node      BLOB NOT NULL,
    signature BLOB NOT NULL,
    PRIMARY KEY (kind, item_id)
);
-- Follows the server cannot see (inbox.rs, plan-d4-follows.md D4.4): sealed notes left for an
-- account, follower keys under mailbox IDs, and each owner's signed feed-token hash.
CREATE TABLE IF NOT EXISTS inbox (
    id           INTEGER PRIMARY KEY,
    recipient_id TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    note         BLOB NOT NULL,
    created_ms   INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS inbox_recipient ON inbox(recipient_id, id);
CREATE TABLE IF NOT EXISTS mailboxes (
    mailbox    TEXT NOT NULL,
    epoch      INTEGER NOT NULL,
    owner_id   TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    envelope   BLOB NOT NULL,
    created_ms INTEGER NOT NULL,
    PRIMARY KEY (mailbox, epoch)
);
CREATE INDEX IF NOT EXISTS mailboxes_owner ON mailboxes(owner_id);
-- Mailboxes their owner emptied (a follower removed): closed for good, so another of the owner's
-- phones that has not heard of the removal yet cannot hand that follower a key again.
CREATE TABLE IF NOT EXISTS closed_mailboxes (
    mailbox  TEXT PRIMARY KEY,
    owner_id TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE
);
CREATE TABLE IF NOT EXISTS feed_tokens (
    owner_id  TEXT PRIMARY KEY REFERENCES accounts(account_id) ON DELETE CASCADE,
    epoch     INTEGER NOT NULL,
    hash      BLOB NOT NULL,
    signature BLOB NOT NULL
);
CREATE TABLE IF NOT EXISTS device_trust (
    account_id TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
    device_fp  BLOB NOT NULL,
    PRIMARY KEY (account_id, device_fp)
);
";

/// Bytes one account's rows take, a query per table, with the account as ?1. Each row counts what
/// it holds, its signature, and 256 bytes for the row and its indexes.
const WRITTEN_BY: [&str; 17] = [
    "SELECT COALESCE(SUM(LENGTH(body) + LENGTH(signature) + 256), 0) FROM posts WHERE owner_id = ?1",
    "SELECT COALESCE(SUM(LENGTH(body) + LENGTH(signature) + 256), 0) FROM comments WHERE author_id = ?1",
    "SELECT COALESCE(SUM(LENGTH(body) + LENGTH(signature) + 256), 0) FROM messages WHERE sender_id = ?1",
    "SELECT COALESCE(SUM(LENGTH(body) + COALESCE(LENGTH(signature), 0) + 256), 0)
       FROM events WHERE owner_id = ?1",
    "SELECT COALESCE(SUM(LENGTH(body) + COALESCE(LENGTH(signature), 0) + 256), 0)
       FROM public_routes WHERE owner_id = ?1",
    "SELECT COALESCE(SUM(LENGTH(geometry) + COALESCE(LENGTH(signature), 0) + 256), 0)
       FROM segments WHERE owner_id = ?1",
    "SELECT COALESCE(SUM(LENGTH(signature) + 256), 0) FROM efforts WHERE account_id = ?1",
    "SELECT COALESCE(SUM(LENGTH(title) + COALESCE(LENGTH(title_sealed), 0)
       + COALESCE(LENGTH(signature), 0) + 256), 0) FROM challenges WHERE owner_id = ?1",
    "SELECT COALESCE(SUM(LENGTH(signature) + 256), 0) FROM challenge_entries WHERE account_id = ?1",
    "SELECT COALESCE(SUM(LENGTH(c.public_key) + LENGTH(c.name) + LENGTH(c.description)
       + COALESCE(LENGTH(c.info_sealed), 0) + 256), 0)
       FROM club_members m JOIN clubs c ON c.club_id = m.club_id
       WHERE m.account_id = ?1 AND m.role = 'owner'",
    "SELECT COALESCE(SUM(LENGTH(envelope) + 256), 0) FROM group_keys WHERE sealed_by = ?1",
    "SELECT COALESCE(SUM(LENGTH(envelope) + 256), 0) FROM mailboxes WHERE owner_id = ?1",
    "SELECT 256 * COUNT(*) FROM closed_mailboxes WHERE owner_id = ?1",
    "SELECT 256 * COUNT(*) FROM conversations WHERE created_by = ?1",
    "SELECT COALESCE(SUM(COALESCE(LENGTH(stamp), 0) + COALESCE(LENGTH(deletion), 0) + 256), 0)
       FROM item_versions WHERE owner_id = ?1",
    "SELECT COALESCE(SUM(LENGTH(tombstone) + 256), 0) FROM blobs
       WHERE account_id = ?1 AND deleted = 1",
    "SELECT COALESCE(SUM(LENGTH(signature) + 256), 0) FROM feed_tokens WHERE owner_id = ?1",
];

/// The same over everyone, with backups, media, sealed notes and live share updates.
const STORED_TOTAL: [&str; 19] = [
    "SELECT COALESCE(SUM(size), 0) FROM blobs WHERE deleted = 0",
    "SELECT COALESCE(SUM(size), 0) FROM media",
    "SELECT COALESCE(SUM(LENGTH(body) + LENGTH(signature) + 256), 0) FROM posts",
    "SELECT COALESCE(SUM(LENGTH(body) + LENGTH(signature) + 256), 0) FROM comments",
    "SELECT COALESCE(SUM(LENGTH(body) + LENGTH(signature) + 256), 0) FROM messages",
    "SELECT COALESCE(SUM(LENGTH(body) + COALESCE(LENGTH(signature), 0) + 256), 0) FROM events",
    "SELECT COALESCE(SUM(LENGTH(body) + COALESCE(LENGTH(signature), 0) + 256), 0)
       FROM public_routes",
    "SELECT COALESCE(SUM(LENGTH(geometry) + COALESCE(LENGTH(signature), 0) + 256), 0)
       FROM segments",
    "SELECT COALESCE(SUM(LENGTH(signature) + 256), 0) FROM efforts",
    "SELECT COALESCE(SUM(LENGTH(title) + COALESCE(LENGTH(title_sealed), 0)
       + COALESCE(LENGTH(signature), 0) + 256), 0) FROM challenges",
    "SELECT COALESCE(SUM(LENGTH(signature) + 256), 0) FROM challenge_entries",
    "SELECT COALESCE(SUM(LENGTH(public_key) + LENGTH(name) + LENGTH(description)
       + COALESCE(LENGTH(info_sealed), 0) + 256), 0) FROM clubs",
    "SELECT COALESCE(SUM(LENGTH(envelope) + 256), 0) FROM group_keys",
    "SELECT COALESCE(SUM(LENGTH(envelope) + 256), 0) FROM mailboxes",
    "SELECT 256 * ((SELECT COUNT(*) FROM closed_mailboxes) + (SELECT COUNT(*) FROM conversations))",
    "SELECT COALESCE(SUM(COALESCE(LENGTH(stamp), 0) + COALESCE(LENGTH(deletion), 0) + 256), 0)
       FROM item_versions",
    "SELECT COALESCE(SUM(LENGTH(tombstone) + 256), 0) FROM blobs WHERE deleted = 1",
    "SELECT COALESCE(SUM(LENGTH(note) + 256), 0) FROM inbox",
    "SELECT COALESCE(SUM(LENGTH(body) + 256), 0) FROM live_updates",
];

/// Indexes made once the layout is up to date (some of their columns are added then). Sizes and
/// the columns a listing reads come after the stored bytes in `blobs` and `media`: without an
/// index that holds them, every total and listing reads through all of those bytes (audit
/// 2026-12-01).
const INDEXES: &str = "
CREATE INDEX IF NOT EXISTS blobs_room ON blobs(account_id, deleted, size);
CREATE INDEX IF NOT EXISTS blobs_list
  ON blobs(account_id, seq, withdrawn, blob_id, kind, size, deleted, counter, updated_ms, tombstone);
CREATE INDEX IF NOT EXISTS media_room ON media(owner_id, created_ms, size, media_id, post_id);
DROP INDEX IF EXISTS blobs_seq;
DROP INDEX IF EXISTS media_owner;
CREATE INDEX IF NOT EXISTS events_owner ON events(owner_id);
CREATE INDEX IF NOT EXISTS public_routes_owner ON public_routes(owner_id);
CREATE INDEX IF NOT EXISTS segments_owner ON segments(owner_id);
CREATE INDEX IF NOT EXISTS efforts_account ON efforts(account_id, segment_id);
CREATE INDEX IF NOT EXISTS challenges_owner ON challenges(owner_id);
CREATE INDEX IF NOT EXISTS challenge_entries_account ON challenge_entries(account_id);
CREATE INDEX IF NOT EXISTS group_keys_sealer ON group_keys(sealed_by);
CREATE INDEX IF NOT EXISTS closed_mailboxes_owner ON closed_mailboxes(owner_id);
CREATE INDEX IF NOT EXISTS item_versions_owner ON item_versions(owner_id);
";

/// How a blob upload ended.
pub enum PutOutcome {
    /// Stored; this is the blob's new version number.
    Stored(i64),
    /// Another device changed the blob first; the counter it holds now.
    Conflict(i64),
    /// Storing it would pass the account's storage limit.
    OverQuota,
    /// The item is signed and this version is not: an older app. Refused, so nothing goes back
    /// to "made before signatures".
    Unsigned,
    /// Health data, and the member has said no to backing it up.
    HealthOff,
}

/// How a deletion went.
pub enum DeleteOutcome {
    /// Deleted; this is the deletion's version number.
    Deleted(i64),
    Missing,
    /// The item is signed and the deletion is not (an older app).
    Unsigned,
    /// The deletion's counter does not go past the item's, which is this.
    Stale(i64),
}

pub struct BlobRow {
    pub id: String,
    pub kind: String,
    pub seq: i64,
    pub size: i64,
    pub deleted: bool,
    pub counter: i64,
    pub tombstone: Option<Vec<u8>>,
}

pub struct BlobData {
    pub kind: String,
    pub seq: i64,
    pub counter: i64,
    pub wrapped_key: Vec<u8>,
    pub body: Vec<u8>,
    pub deleted: bool,
}

const KEEP_HIDDEN: &str = "
CREATE TRIGGER IF NOT EXISTS keep_hidden_posts AFTER INSERT ON posts
WHEN EXISTS (SELECT 1 FROM verdicts WHERE kind = 'post' AND item_id = NEW.post_id AND hidden = 1)
BEGIN UPDATE posts SET hidden = 1 WHERE post_id = NEW.post_id; END;
CREATE TRIGGER IF NOT EXISTS keep_hidden_comments AFTER INSERT ON comments
WHEN EXISTS (SELECT 1 FROM verdicts WHERE kind = 'comment' AND item_id = NEW.comment_id AND hidden = 1)
BEGIN UPDATE comments SET hidden = 1 WHERE comment_id = NEW.comment_id; END;
CREATE TRIGGER IF NOT EXISTS keep_hidden_clubs AFTER INSERT ON clubs
WHEN EXISTS (SELECT 1 FROM verdicts WHERE kind = 'club' AND item_id = NEW.club_id AND hidden = 1)
BEGIN UPDATE clubs SET hidden = 1 WHERE club_id = NEW.club_id; END;
CREATE TRIGGER IF NOT EXISTS keep_hidden_events AFTER INSERT ON events
WHEN EXISTS (SELECT 1 FROM verdicts WHERE kind = 'event' AND item_id = NEW.event_id AND hidden = 1)
BEGIN UPDATE events SET hidden = 1 WHERE event_id = NEW.event_id; END;
CREATE TRIGGER IF NOT EXISTS keep_hidden_segments AFTER INSERT ON segments
WHEN EXISTS (SELECT 1 FROM verdicts WHERE kind = 'segment' AND item_id = NEW.segment_id AND hidden = 1)
BEGIN UPDATE segments SET hidden = 1 WHERE segment_id = NEW.segment_id; END;
CREATE TRIGGER IF NOT EXISTS keep_hidden_efforts AFTER INSERT ON efforts
WHEN EXISTS (SELECT 1 FROM verdicts WHERE kind = 'effort' AND item_id = NEW.effort_id AND hidden = 1)
BEGIN UPDATE efforts SET hidden = 1 WHERE effort_id = NEW.effort_id; END;
CREATE TRIGGER IF NOT EXISTS keep_hidden_public_routes AFTER INSERT ON public_routes
WHEN EXISTS (SELECT 1 FROM verdicts WHERE kind = 'route' AND item_id = NEW.route_id AND hidden = 1)
BEGIN UPDATE public_routes SET hidden = 1 WHERE route_id = NEW.route_id; END;
CREATE TRIGGER IF NOT EXISTS keep_hidden_challenges AFTER INSERT ON challenges
WHEN EXISTS (SELECT 1 FROM verdicts WHERE kind = 'challenge' AND item_id = NEW.challenge_id AND hidden = 1)
BEGIN UPDATE challenges SET hidden = 1 WHERE challenge_id = NEW.challenge_id; END;
";

impl Db {
    pub fn open(path: &Path) -> rusqlite::Result<Self> {
        let c = Connection::open(path)?;
        c.execute_batch(SCHEMA)?;
        let existing: Vec<String> = c
            .prepare("SELECT name FROM pragma_table_info('accounts')")?
            .query_map([], |r| r.get(0))?
            .collect::<Result<_, _>>()?;
        for (name, sql) in ADDED_COLUMNS {
            if !existing.iter().any(|e| e == name) {
                c.execute_batch(sql)?;
            }
        }
        for (table, name, sql) in OWNER_SIGNATURE_COLUMNS {
            let have: Vec<String> = c
                .prepare(&format!("SELECT name FROM pragma_table_info('{table}')"))?
                .query_map([], |r| r.get(0))?
                .collect::<Result<_, _>>()?;
            if !have.iter().any(|e| e == name) {
                c.execute_batch(sql)?;
            }
        }
        let blobs: Vec<String> = c
            .prepare("SELECT name FROM pragma_table_info('blobs')")?
            .query_map([], |r| r.get(0))?
            .collect::<Result<_, _>>()?;
        for (name, sql) in BLOB_COLUMNS {
            if !blobs.iter().any(|e| e == name) {
                c.execute_batch(sql)?;
            }
        }
        let sessions: Vec<String> = c
            .prepare("SELECT name FROM pragma_table_info('sessions')")?
            .query_map([], |r| r.get(0))?
            .collect::<Result<_, _>>()?;
        for (name, sql) in SESSION_COLUMNS {
            if !sessions.iter().any(|e| e == name) {
                c.execute_batch(sql)?;
            }
        }
        let profiles: Vec<String> = c
            .prepare("SELECT name FROM pragma_table_info('profiles')")?
            .query_map([], |r| r.get(0))?
            .collect::<Result<_, _>>()?;
        for (name, sql) in PROFILE_COLUMNS {
            if !profiles.iter().any(|e| e == name) {
                c.execute_batch(sql)?;
            }
        }
        let conv_members: Vec<String> = c
            .prepare("SELECT name FROM pragma_table_info('conv_members')")?
            .query_map([], |r| r.get(0))?
            .collect::<Result<_, _>>()?;
        for (name, sql) in CONV_MEMBER_COLUMNS {
            if !conv_members.iter().any(|e| e == name) {
                c.execute_batch(sql)?;
            }
        }
        let reports: Vec<String> = c
            .prepare("SELECT name FROM pragma_table_info('reports')")?
            .query_map([], |r| r.get(0))?
            .collect::<Result<_, _>>()?;
        for (name, sql) in REPORT_COLUMNS {
            if !reports.iter().any(|e| e == name) {
                c.execute_batch(sql)?;
            }
        }
        let child_holds: Vec<String> = c
            .prepare("SELECT name FROM pragma_table_info('child_holds')")?
            .query_map([], |r| r.get(0))?
            .collect::<Result<_, _>>()?;
        let evidence: Vec<String> = c
            .prepare("SELECT name FROM pragma_table_info('held_evidence')")?
            .query_map([], |r| r.get(0))?
            .collect::<Result<_, _>>()?;
        for (name, sql) in HELD_EVIDENCE_COLUMNS {
            if !evidence.iter().any(|e| e == name) {
                c.execute_batch(sql)?;
            }
        }
        for (name, sql) in CHILD_HOLD_COLUMNS {
            if !child_holds.iter().any(|e| e == name) {
                c.execute_batch(sql)?;
            }
        }
        let notifications: Vec<String> = c
            .prepare("SELECT name FROM pragma_table_info('notifications')")?
            .query_map([], |r| r.get(0))?
            .collect::<Result<_, _>>()?;
        for (name, sql) in NOTIFICATION_COLUMNS {
            if !notifications.iter().any(|e| e == name) {
                c.execute_batch(sql)?;
            }
        }
        let mod_items: Vec<String> = c
            .prepare("SELECT name FROM pragma_table_info('mod_items')")?
            .query_map([], |r| r.get(0))?
            .collect::<Result<_, _>>()?;
        for (name, sql) in MOD_ITEM_COLUMNS {
            if !mod_items.iter().any(|e| e == name) {
                c.execute_batch(sql)?;
            }
        }
        // Reports stay on the node that took them (cluster.rs NODE_LOCAL): a node that copied
        // them before stops noting their changes before anything below touches them.
        crate::cluster::drop_local_triggers(&c)?;
        // Nobody reads report text (ADR 0029, safety review M7): what was typed before is
        // cleared once, and who started a hold moves to its own node-local table. Both run on
        // every start and change nothing the second time.
        c.execute_batch(
            "UPDATE reports SET reason = '' WHERE reason != '';
             INSERT OR IGNORE INTO hold_starters (hold_id, reporter_id)
               SELECT hold_id, reporter_id FROM child_holds WHERE reporter_id IS NOT NULL
                 AND reporter_id IN (SELECT account_id FROM accounts);
             UPDATE child_holds SET reporter_id = NULL WHERE reporter_id IS NOT NULL;",
        )?;
        let clubs: Vec<String> = c
            .prepare("SELECT name FROM pragma_table_info('clubs')")?
            .query_map([], |r| r.get(0))?
            .collect::<Result<_, _>>()?;
        for (name, sql) in CLUB_COLUMNS {
            if !clubs.iter().any(|e| e == name) {
                c.execute_batch(sql)?;
            }
        }
        let challenges: Vec<String> = c
            .prepare("SELECT name FROM pragma_table_info('challenges')")?
            .query_map([], |r| r.get(0))?
            .collect::<Result<_, _>>()?;
        for (name, sql) in CHALLENGE_COLUMNS {
            if !challenges.iter().any(|e| e == name) {
                c.execute_batch(sql)?;
            }
        }
        // The database remembers which version of the layout it has. A server older than the
        // data refuses to start rather than misread it; a newer one upgrades it above.
        let have: i64 = c.query_row("PRAGMA user_version", [], |r| r.get(0))?;
        if have > SCHEMA_VERSION {
            return Err(rusqlite::Error::InvalidParameterName(format!(
                "this database was written by a newer server (layout {have}, this server knows {SCHEMA_VERSION}); install the newer server"
            )));
        }
        if have < 13 {
            // Layout 13 (full review 2026-11-17), once: a profile's moderation is keyed by its
            // account, not its username, so a freed name never inherits reports, holds or
            // evidence; reports of names no account has any more are settled. Message reports
            // and holds learn whose the item was.
            let now = crate::now_ms() as i64;
            c.execute_batch(&format!(
                "UPDATE reports SET target_id = (SELECT account_id FROM accounts WHERE username = reports.target_id)
                   WHERE target_kind = 'profile' AND target_id IN (SELECT username FROM accounts);
                 UPDATE reports SET reporter_id = NULL, revealed = NULL, settled_ms = {now},
                        status = CASE status WHEN 'open' THEN 'settled' ELSE status END
                   WHERE target_kind = 'profile' AND settled_ms IS NULL AND target_id NOT IN (SELECT account_id FROM accounts);
                 UPDATE OR IGNORE mod_items SET item_id = (SELECT account_id FROM accounts WHERE username = mod_items.item_id)
                   WHERE kind = 'profile' AND item_id IN (SELECT username FROM accounts);
                 UPDATE child_holds SET item_id = (SELECT account_id FROM accounts WHERE username = child_holds.item_id)
                   WHERE kind = 'profile' AND item_id IN (SELECT username FROM accounts);
                 UPDATE OR IGNORE held_evidence SET item_id = (SELECT account_id FROM accounts WHERE username = held_evidence.item_id)
                   WHERE kind LIKE 'profile%' AND item_id IN (SELECT username FROM accounts);
                 UPDATE mod_log SET item_id = (SELECT account_id FROM accounts WHERE username = mod_log.item_id)
                   WHERE kind = 'profile' AND item_id IN (SELECT username FROM accounts);
                 UPDATE strikes SET item_id = (SELECT account_id FROM accounts WHERE username = strikes.item_id)
                   WHERE kind = 'profile' AND item_id IN (SELECT username FROM accounts);
                 UPDATE OR IGNORE appeals SET item_id = (SELECT account_id FROM accounts WHERE username = appeals.item_id)
                   WHERE kind = 'profile' AND item_id IN (SELECT username FROM accounts);
                 UPDATE notifications SET target = 'profile:' || (SELECT account_id FROM accounts WHERE username = substr(notifications.target, 9))
                   WHERE target LIKE 'profile:%' AND substr(target, 9) IN (SELECT username FROM accounts);
                 UPDATE reports SET target_owner = (SELECT sender_id FROM messages WHERE message_id = reports.target_id)
                   WHERE target_kind = 'message' AND target_owner IS NULL;
                 UPDATE child_holds SET owner_id = (SELECT owner_id FROM mod_items m WHERE m.kind = child_holds.kind AND m.item_id = child_holds.item_id)
                   WHERE owner_id IS NULL;"
            ))?;
        }
        // What older apps sent as a report's "revealed" content is no longer kept (goals check
        // 2026-11-25); anything kept before goes at start. Repeatable, and no layout change, so
        // an older server can still open this database after a rollback.
        // Deleted and cleared values are overwritten (secure_delete, in SCHEMA; independent review
        // 2026-11-25, S2); what was emptied here from before is scrubbed from free space once.
        let emptied = c.execute(
            "UPDATE reports SET revealed = NULL WHERE revealed IS NOT NULL",
            [],
        )?;
        if emptied > 0 {
            c.execute_batch("VACUUM;")?;
        }
        // Accounts that said no to health backup before routes, routines and places counted as
        // health data (1156fd8) may still have those stored: withdrawn as a "no" does now.
        // Repeatable; does nothing once they are gone (review LOW 2026-11-25).
        c.execute(
            "UPDATE blobs SET deleted = 1, withdrawn = 1, body = X'', wrapped_key = X'', size = 0,
                tombstone = NULL, updated_ms = ?1
             WHERE kind IN ('activity', 'activity_info', 'route', 'strength', 'places')
               AND deleted = 0
               AND account_id IN (SELECT account_id FROM health_backup_off)",
            [crate::now_ms() as i64],
        )?;
        // Signed deletions of withdrawn items made before they were listed (review of e78a3d9,
        // 3): each is listed once, under a new number, so the account's other phones learn of
        // it. Rows emptied by a "no" have no tombstone and stay out. Repeatable; no layout change.
        let unlisted: Vec<(String, String)> = c
            .prepare(
                "SELECT account_id, blob_id FROM blobs
                 WHERE withdrawn = 1 AND deleted = 1 AND tombstone IS NOT NULL",
            )?
            .query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?
            .collect::<rusqlite::Result<_>>()?;
        for (account, blob) in unlisted {
            c.execute(
                "UPDATE blobs SET withdrawn = 0,
                    seq = (SELECT COALESCE(MAX(seq), 0) + 1 FROM blobs WHERE account_id = ?1)
                 WHERE account_id = ?1 AND blob_id = ?2",
                params![account, blob],
            )?;
        }
        // An item hidden by a signed verdict stays hidden if it is deleted and made again with the
        // same id (the verdict outlives the item).
        c.execute_batch(KEEP_HIDDEN)?;
        c.execute_batch(INDEXES)?;
        c.pragma_update(None, "user_version", SCHEMA_VERSION)?;
        Ok(Db(c))
    }

    pub fn set_recovery(
        &self,
        account_id: &str,
        bundle: &[u8],
        check: &[u8],
    ) -> rusqlite::Result<()> {
        self.0.execute(
            "UPDATE accounts SET recovery_bundle = ?2, recovery_check = ?3 WHERE account_id = ?1",
            params![account_id, bundle, check],
        )?;
        Ok(())
    }

    pub fn has_recovery(&self, account_id: &str) -> rusqlite::Result<bool> {
        self.0.query_row(
            "SELECT recovery_bundle IS NOT NULL AND recovery_check IS NOT NULL
             FROM accounts WHERE account_id = ?1",
            [account_id],
            |r| r.get(0),
        )
    }

    pub fn recovery(&self, username: &str) -> rusqlite::Result<Option<Recovery>> {
        self.0
            .query_row(
                "SELECT account_id, recovery_bundle, recovery_check FROM accounts
                 WHERE username = ?1 AND recovery_bundle IS NOT NULL AND recovery_check IS NOT NULL",
                [username],
                |r| {
                    Ok(Recovery {
                        account_id: r.get(0)?,
                        bundle: r.get(1)?,
                        check: r.get(2)?,
                    })
                },
            )
            .optional()
    }

    /// Replaces the password file and key bundle (password change or recovery), and the recovery
    /// values when given, in one transaction. Every passkey goes with the old password: one added
    /// by someone who knew it would otherwise sign straight back in. The owner adds theirs again.
    pub fn replace_credentials(
        &mut self,
        account_id: &str,
        password_file: &[u8],
        key_bundle: &[u8],
        recovery: Option<(&[u8], &[u8])>,
    ) -> rusqlite::Result<()> {
        let tx = self.0.transaction()?;
        tx.execute(
            "UPDATE accounts SET password_file = ?2, key_bundle = ?3 WHERE account_id = ?1",
            params![account_id, password_file, key_bundle],
        )?;
        if let Some((bundle, check)) = recovery {
            tx.execute(
                "UPDATE accounts SET recovery_bundle = ?2, recovery_check = ?3 WHERE account_id = ?1",
                params![account_id, bundle, check],
            )?;
        }
        tx.execute("DELETE FROM passkeys WHERE account_id = ?1", [account_id])?;
        tx.commit()
    }

    /// Stores or replaces a blob. `base_seq` is the version being replaced (0 for a new blob).
    #[allow(clippy::too_many_arguments)]
    pub fn blob_put(
        &mut self,
        account_id: &str,
        id: &str,
        kind: &str,
        wrapped_key: &[u8],
        body: &[u8],
        base_seq: i64,
        now: i64,
        quota: u64,
        counter: i64,
    ) -> rusqlite::Result<PutOutcome> {
        let tx = self.0.transaction()?;
        // Asked again here: the member may have said no, and had the stored items emptied, after
        // the request was first checked.
        if crate::blobs::HEALTH_KINDS.contains(&kind)
            && tx.query_row(
                "SELECT EXISTS(SELECT 1 FROM health_backup_off WHERE account_id = ?1)",
                [account_id],
                |r| r.get(0),
            )?
        {
            return Ok(PutOutcome::HealthOff);
        }
        let current: Option<(i64, i64, bool, i64)> = tx
            .query_row(
                "SELECT seq, size, deleted, counter FROM blobs WHERE account_id = ?1 AND blob_id = ?2",
                params![account_id, id],
                |r| Ok((r.get(0)?, r.get(1)?, r.get::<_, i64>(2)? != 0, r.get(3)?)),
            )
            .optional()?;
        // Once signed, always signed; and a signed version must be newer than what is here,
        // deletions included. A counter that does not go up means another phone wrote first.
        let have = current.map_or(0, |c| c.3);
        if have > 0 && counter == 0 {
            return Ok(PutOutcome::Unsigned);
        }
        if counter > 0 && counter <= have {
            return Ok(PutOutcome::Conflict(have));
        }
        let current = current.map(|(seq, size, deleted, _)| (seq, size, deleted));
        // A deleted blob can be replaced by a new one under the same id only as a new blob.
        let cur_size = match current {
            Some((_, size, false)) => size,
            _ => 0,
        };
        let expected = match current {
            Some((_, _, true)) | None => 0,
            Some((seq, _, false)) => seq,
        };
        if base_seq != expected {
            return Ok(PutOutcome::Conflict(have));
        }
        let used: i64 = tx.query_row(
            "SELECT COALESCE(SUM(size), 0) FROM blobs WHERE account_id = ?1 AND deleted = 0",
            [account_id],
            |r| r.get(0),
        )?;
        if (used - cur_size + body.len() as i64) as u64 > quota {
            return Ok(PutOutcome::OverQuota);
        }
        let seq: i64 = tx.query_row(
            "SELECT COALESCE(MAX(seq), 0) + 1 FROM blobs WHERE account_id = ?1",
            [account_id],
            |r| r.get(0),
        )?;
        tx.execute(
            "INSERT INTO blobs (account_id, blob_id, kind, seq, wrapped_key, body, size, deleted, updated_ms,
                                counter, tombstone)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, 0, ?8, ?9, NULL)
             ON CONFLICT(account_id, blob_id) DO UPDATE SET
                kind = excluded.kind, seq = excluded.seq, wrapped_key = excluded.wrapped_key,
                body = excluded.body, size = excluded.size, deleted = 0,
                updated_ms = excluded.updated_ms, counter = excluded.counter, tombstone = NULL,
                withdrawn = 0",
            params![account_id, id, kind, seq, wrapped_key, body, body.len() as i64, now, counter],
        )?;
        tx.commit()?;
        Ok(PutOutcome::Stored(seq))
    }

    /// Whether the member said no to backing up health data.
    pub fn health_backup_off(&self, account_id: &str) -> rusqlite::Result<bool> {
        self.0
            .query_row(
                "SELECT 1 FROM health_backup_off WHERE account_id = ?1",
                [account_id],
                |_| Ok(()),
            )
            .optional()
            .map(|r| r.is_some())
    }

    /// How many times the member has said no to backing up health data (0: never).
    pub fn health_backup_cycles(&self, account_id: &str) -> rusqlite::Result<i64> {
        Ok(self
            .0
            .query_row(
                "SELECT cycles FROM health_backup_cycles WHERE account_id = ?1",
                [account_id],
                |r| r.get(0),
            )
            .optional()?
            .unwrap_or(0))
    }

    /// Records the member's choice about backing up health data. No: the stored activities and
    /// their details are emptied at once and left out of the listing (`withdrawn`), so other
    /// phones keep their own copies; each keeps only its counter. Deletions already made stay as
    /// they are (they hold nothing), so phones still learn of them. Returns how many were emptied.
    pub fn set_health_backup(
        &mut self,
        account_id: &str,
        on: bool,
        now: i64,
    ) -> rusqlite::Result<usize> {
        let tx = self.0.transaction()?;
        let n = if on {
            tx.execute(
                "DELETE FROM health_backup_off WHERE account_id = ?1",
                [account_id],
            )?;
            0
        } else {
            let newly = tx.execute(
                "INSERT INTO health_backup_off (account_id, since_ms) VALUES (?1, ?2)
                 ON CONFLICT(account_id) DO NOTHING",
                params![account_id, now],
            )?;
            // A new "no" (not one repeated): every phone sends its copies again after the next
            // yes, including one that was away meanwhile.
            if newly > 0 {
                tx.execute(
                    "INSERT INTO health_backup_cycles (account_id, cycles) VALUES (?1, 1)
                     ON CONFLICT(account_id) DO UPDATE SET cycles = cycles + 1",
                    [account_id],
                )?;
            }
            tx.execute(
                "UPDATE blobs SET deleted = 1, withdrawn = 1, body = X'', wrapped_key = X'', size = 0,
                    tombstone = NULL, updated_ms = ?2
                 WHERE account_id = ?1 AND kind IN ('activity', 'activity_info', 'route', 'strength', 'places')
                   AND deleted = 0",
                params![account_id, now],
            )?
        };
        tx.commit()?;
        Ok(n)
    }

    /// Bytes the server keeps for everyone: backups, media, everything counted against some
    /// account's written room, sealed notes left without a sign-in, and live share updates. It
    /// reads whole tables, so room.rs asks at most once a minute. The size columns are answered
    /// from covering indexes ([INDEXES]).
    pub fn stored_total(&self) -> rusqlite::Result<u64> {
        let mut total = 0u64;
        for sql in STORED_TOTAL {
            let n: i64 = self.0.query_row(sql, [], |r| r.get(0))?;
            total = total.saturating_add(n.max(0) as u64);
        }
        Ok(total)
    }

    /// Bytes one account keeps in everything it writes besides backups and media: posts,
    /// comments, messages, events, routes, segments, efforts, challenges, clubs, keys, mailboxes
    /// and signed versions and deletions, each with its signature and 256 bytes for the row.
    pub fn written_by(&self, account_id: &str) -> rusqlite::Result<u64> {
        let mut total = 0u64;
        for sql in WRITTEN_BY {
            let n: i64 = self.0.query_row(sql, [account_id], |r| r.get(0))?;
            total = total.saturating_add(n.max(0) as u64);
        }
        Ok(total)
    }

    /// Blobs changed after `since`, oldest change first.
    pub fn blob_list(
        &self,
        account_id: &str,
        since: i64,
        limit: usize,
    ) -> rusqlite::Result<Vec<BlobRow>> {
        let mut stmt = self.0.prepare(
            "SELECT blob_id, kind, seq, size, deleted, counter, tombstone FROM blobs
             WHERE account_id = ?1 AND seq > ?2 AND withdrawn = 0 ORDER BY seq LIMIT ?3",
        )?;
        let rows = stmt.query_map(params![account_id, since, limit as i64], |r| {
            Ok(BlobRow {
                id: r.get(0)?,
                kind: r.get(1)?,
                seq: r.get(2)?,
                size: r.get(3)?,
                deleted: r.get::<_, i64>(4)? != 0,
                counter: r.get(5)?,
                tombstone: r.get(6)?,
            })
        })?;
        rows.collect()
    }

    pub fn blob_get(&self, account_id: &str, id: &str) -> rusqlite::Result<Option<BlobData>> {
        self.0
            .query_row(
                "SELECT kind, seq, wrapped_key, body, deleted, counter FROM blobs
                 WHERE account_id = ?1 AND blob_id = ?2",
                params![account_id, id],
                |r| {
                    Ok(BlobData {
                        kind: r.get(0)?,
                        seq: r.get(1)?,
                        wrapped_key: r.get(2)?,
                        body: r.get(3)?,
                        deleted: r.get::<_, i64>(4)? != 0,
                        counter: r.get(5)?,
                    })
                },
            )
            .optional()
    }

    /// Turns a blob into a deletion marker: the bytes are removed, the id and its new version
    /// stay so other devices learn of the deletion. Returns the version, or None if there was no
    /// such blob.
    pub fn blob_delete(
        &mut self,
        account_id: &str,
        id: &str,
        now: i64,
        signed: Option<(i64, &[u8])>,
    ) -> rusqlite::Result<DeleteOutcome> {
        let tx = self.0.transaction()?;
        let have: Option<i64> = tx
            .query_row(
                "SELECT counter FROM blobs WHERE account_id = ?1 AND blob_id = ?2",
                params![account_id, id],
                |r| r.get(0),
            )
            .optional()?;
        let Some(have) = have else {
            return Ok(DeleteOutcome::Missing);
        };
        match signed {
            None if have > 0 => return Ok(DeleteOutcome::Unsigned),
            Some((counter, _)) if counter <= have => return Ok(DeleteOutcome::Stale(have)),
            _ => {}
        }
        let (counter, tombstone) = match signed {
            Some((c, t)) => (c, Some(t)),
            None => (0, None),
        };
        let seq: i64 = tx.query_row(
            "SELECT COALESCE(MAX(seq), 0) + 1 FROM blobs WHERE account_id = ?1",
            [account_id],
            |r| r.get(0),
        )?;
        tx.execute(
            // A deletion is listed even for an item withdrawn when health backup was turned off,
            // so the account's other phones learn of it and do not send their copy up again
            // (independent review 2026-11-25, core L1). Only a signed one: a token alone never
            // deletes what the phones hold (review of e78a3d9, 2).
            "UPDATE blobs SET seq = ?3, deleted = 1, body = x'', wrapped_key = x'', size = 0,
                 updated_ms = ?4, counter = ?5, tombstone = ?6,
                 withdrawn = CASE WHEN ?6 IS NULL THEN withdrawn ELSE 0 END
             WHERE account_id = ?1 AND blob_id = ?2",
            params![account_id, id, seq, now, counter, tombstone],
        )?;
        tx.commit()?;
        Ok(DeleteOutcome::Deleted(seq))
    }

    /// Signs out one session.
    pub fn end_session(&self, token_hash: &[u8]) -> rusqlite::Result<()> {
        self.0
            .execute("DELETE FROM sessions WHERE token_hash = ?1", [token_hash])?;
        Ok(())
    }

    /// After a password change or recovery: no device of the account may sign in with its
    /// device key any more, except the one given (the device that made the change, if known).
    pub fn untrust_devices(&self, account_id: &str, keep: Option<&[u8]>) -> rusqlite::Result<()> {
        match keep {
            Some(k) => self.0.execute(
                "DELETE FROM device_trust WHERE account_id = ?1 AND device_fp <> ?2",
                params![account_id, k],
            )?,
            None => self.0.execute(
                "DELETE FROM device_trust WHERE account_id = ?1",
                [account_id],
            )?,
        };
        Ok(())
    }

    /// Whether the device may sign in with its device key.
    pub fn device_trusted(&self, account_id: &str, device_fp: &[u8]) -> rusqlite::Result<bool> {
        Ok(self
            .0
            .query_row(
                "SELECT 1 FROM device_trust WHERE account_id = ?1 AND device_fp = ?2",
                params![account_id, device_fp],
                |_| Ok(()),
            )
            .optional()?
            .is_some())
    }

    /// Lets the device sign in with its device key again.
    pub fn trust_device(&self, account_id: &str, device_fp: &[u8]) -> rusqlite::Result<()> {
        self.0.execute(
            "INSERT OR IGNORE INTO device_trust (account_id, device_fp) VALUES (?1, ?2)",
            params![account_id, device_fp],
        )?;
        Ok(())
    }

    /// Signs out every session of the account except the one given (if any).
    pub fn end_sessions(&self, account_id: &str, keep: Option<&[u8]>) -> rusqlite::Result<()> {
        match keep {
            Some(k) => self.0.execute(
                "DELETE FROM sessions WHERE account_id = ?1 AND token_hash <> ?2",
                params![account_id, k],
            )?,
            None => self
                .0
                .execute("DELETE FROM sessions WHERE account_id = ?1", [account_id])?,
        };
        Ok(())
    }

    pub fn account_by_username(&self, username: &str) -> rusqlite::Result<Option<Account>> {
        self.0
            .query_row(
                "SELECT account_id, password_file FROM accounts WHERE username = ?1",
                [username],
                |r| {
                    Ok(Account {
                        account_id: r.get(0)?,
                        password_file: r.get(1)?,
                    })
                },
            )
            .optional()
    }

    /// Creates the account. Returns false (and changes nothing) when the name is taken.
    pub fn create_account(
        &self,
        account_id: &str,
        username: &str,
        password_file: &[u8],
        kdf_version: u8,
        now_ms: i64,
    ) -> rusqlite::Result<bool> {
        let n = self.0.execute(
            "INSERT OR IGNORE INTO accounts
             (account_id, username, password_file, kdf_version, created_ms)
             VALUES (?1, ?2, ?3, ?4, ?5)",
            params![account_id, username, password_file, kdf_version, now_ms],
        )?;
        Ok(n == 1)
    }

    #[allow(clippy::too_many_arguments)]
    pub fn put_session(
        &self,
        token_hash: &[u8],
        account_id: &str,
        now_ms: i64,
        expires_ms: i64,
        device_name: &str,
        via: &str,
        device_fp: Option<&[u8]>,
    ) -> rusqlite::Result<()> {
        self.0.execute(
            "INSERT INTO sessions
             (token_hash, account_id, created_ms, expires_ms, device_name, last_seen_ms, via, device_fp)
             VALUES (?1, ?2, ?3, ?4, ?5, ?3, ?6, ?7)",
            params![token_hash, account_id, now_ms, expires_ms, device_name, via, device_fp],
        )?;
        Ok(())
    }

    /// The account's signed-in devices, newest first.
    pub fn devices(&self, account_id: &str) -> rusqlite::Result<Vec<Device>> {
        let mut stmt = self.0.prepare(
            "SELECT lower(hex(substr(token_hash, 1, 16))),
                    CASE WHEN device_name = '' THEN 'Unnamed device' ELSE device_name END,
                    created_ms, last_seen_ms, device_fp
             FROM sessions WHERE account_id = ?1 ORDER BY created_ms DESC",
        )?;
        let rows = stmt.query_map([account_id], |r| {
            Ok(Device {
                id: r.get(0)?,
                name: r.get(1)?,
                created_ms: r.get(2)?,
                last_seen_ms: r.get(3)?,
                device_fp: r.get(4)?,
            })
        })?;
        rows.collect()
    }

    /// Ends one of the account's sessions. False when there is no such device. The device's key
    /// stops opening a session here too (`device_trust`): signed out means it needs the password
    /// (or a new pairing) to come back, not just its own key. It stays in the ledger until taken
    /// out there.
    pub fn delete_device(&self, account_id: &str, id: &str) -> rusqlite::Result<bool> {
        let tx = self.0.unchecked_transaction()?;
        let fp: Option<Option<Vec<u8>>> = tx
            .query_row(
                "SELECT device_fp FROM sessions
                 WHERE account_id = ?1 AND lower(hex(substr(token_hash, 1, 16))) = ?2",
                params![account_id, id],
                |r| r.get(0),
            )
            .optional()?;
        let Some(fp) = fp else { return Ok(false) };
        tx.execute(
            "DELETE FROM sessions
             WHERE account_id = ?1 AND lower(hex(substr(token_hash, 1, 16))) = ?2",
            params![account_id, id],
        )?;
        match fp {
            Some(fp) => {
                // The device is signed out everywhere it is signed in, and its key stops working.
                tx.execute(
                    "DELETE FROM sessions WHERE account_id = ?1 AND device_fp = ?2",
                    params![account_id, fp],
                )?;
                tx.execute(
                    "DELETE FROM device_trust WHERE account_id = ?1 AND device_fp = ?2",
                    params![account_id, fp],
                )?;
            }
            None => {
                // A session not tied to a device key yet could be any device whose key is
                // trusted but has no session of its own: none of those keys works any more, so
                // whichever phone it was needs the password to come back.
                tx.execute(
                    "DELETE FROM device_trust WHERE account_id = ?1 AND device_fp NOT IN (
                        SELECT device_fp FROM sessions WHERE account_id = ?1 AND device_fp IS NOT NULL)",
                    [account_id],
                )?;
            }
        }
        tx.commit()?;
        Ok(true)
    }

    /// Removes the account and, through the database's cascade, its sessions and blobs.
    pub fn delete_account(&self, account_id: &str) -> rusqlite::Result<()> {
        let tx = self.0.unchecked_transaction()?;
        // The account's own follower keys go with it; everything else that is the account's
        // follows through the database's cascades. Conversations and clubs it started go on for
        // the others, and public segments it drew stay without its name.
        tx.execute(
            "DELETE FROM group_scopes WHERE scope = ?1",
            [crate::groups::followers_scope(account_id)],
        )?;
        // What a child-safety hold keeps is copied out first, in the same transaction
        // (compliance review 2.5): deleting an account cannot destroy evidence.
        crate::moderation::keep_held_of_account(self, account_id, crate::now_ms() as i64)?;
        // Its held items' moderation rows stay (owner unset), so the hold can still be confirmed
        // by more members' reports and its evidence kept (full review 2026-11-17).
        tx.execute(
            "UPDATE mod_items SET owner_id = NULL WHERE owner_id = ?1 AND child_hold = 1",
            [account_id],
        )?;
        // Its photos' ids are never used again by anyone (media.rs).
        tx.execute(
            "INSERT OR IGNORE INTO media_spent (media_id, spent_ms) SELECT media_id, ?2 FROM media WHERE owner_id = ?1",
            rusqlite::params![account_id, crate::now_ms() as i64],
        )?;
        // No club is left without an owner: each passes to another member, or goes.
        crate::clubs::leave_owned_clubs(self, account_id)?;
        tx.execute("DELETE FROM accounts WHERE account_id = ?1", [account_id])?;
        tx.commit()
    }

    pub fn session(&self, token_hash: &[u8], now_ms: i64) -> rusqlite::Result<Option<Session>> {
        // Note when the device was last used, at most once a minute, for the device list.
        self.0.execute(
            "UPDATE sessions SET last_seen_ms = ?2
             WHERE token_hash = ?1 AND expires_ms > ?2 AND last_seen_ms < ?2 - 60000",
            params![token_hash, now_ms],
        )?;
        self.0
            .query_row(
                "SELECT a.account_id, a.username, s.created_ms, s.via, s.device_fp FROM sessions s
                 JOIN accounts a ON a.account_id = s.account_id
                 WHERE s.token_hash = ?1 AND s.expires_ms > ?2",
                params![token_hash, now_ms],
                |r| {
                    Ok(Session {
                        account_id: r.get(0)?,
                        username: r.get(1)?,
                        created_ms: r.get(2)?,
                        via: r.get(3)?,
                        device: r.get(4)?,
                    })
                },
            )
            .optional()
    }

    pub fn purge_expired(&self, now_ms: i64) -> rusqlite::Result<()> {
        self.0
            .execute("DELETE FROM sessions WHERE expires_ms <= ?1", [now_ms])?;
        Ok(())
    }

    pub fn set_key_bundle(&self, account_id: &str, bundle: &[u8]) -> rusqlite::Result<()> {
        self.0.execute(
            "UPDATE accounts SET key_bundle = ?2 WHERE account_id = ?1",
            params![account_id, bundle],
        )?;
        Ok(())
    }

    pub fn key_bundle(&self, account_id: &str) -> rusqlite::Result<Option<Vec<u8>>> {
        self.0
            .query_row(
                "SELECT key_bundle FROM accounts WHERE account_id = ?1",
                [account_id],
                |r| r.get::<_, Option<Vec<u8>>>(0),
            )
            .optional()
            .map(Option::flatten)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// An upload checked before the member said no, and stored after the stored items were
    /// emptied, would put health data back: the storing itself asks again.
    #[test]
    fn health_data_is_not_stored_once_the_member_has_said_no() {
        let (mut db, path) = temp_db("health-no");
        assert!(db.create_account("acc", "pat", b"file", 1, 0).unwrap());
        db.set_health_backup("acc", false, 5).unwrap();
        for kind in crate::blobs::HEALTH_KINDS {
            let out = db
                .blob_put("acc", kind, kind, b"key", b"data", 0, 6, 1_000, 0)
                .unwrap();
            assert!(!matches!(out, PutOutcome::Stored(_)), "{kind}");
        }
        // Other things are still kept.
        let out = db
            .blob_put("acc", "x", "settings", b"key", b"data", 0, 6, 1_000, 0)
            .unwrap();
        assert!(matches!(out, PutOutcome::Stored(_)));
        drop(db);
        let _ = std::fs::remove_file(path);
    }

    fn temp_db(tag: &str) -> (Db, std::path::PathBuf) {
        let path =
            std::env::temp_dir().join(format!("waypoint-db-test-{}-{tag}.db", std::process::id()));
        let _ = std::fs::remove_file(&path);
        (Db::open(&path).unwrap(), path)
    }

    #[test]
    fn a_database_from_a_newer_server_is_refused() {
        let (db, path) = temp_db("newer");
        db.0.pragma_update(None, "user_version", SCHEMA_VERSION + 1)
            .unwrap();
        drop(db);
        let err = Db::open(&path).err().expect("refused");
        assert!(err.to_string().contains("newer server"), "{err}");
        let _ = std::fs::remove_file(path);
    }

    #[test]
    fn what_is_deleted_does_not_stay_readable_in_the_file() {
        // Independent review 2026-11-25 (S2): deleted and cleared values stayed in free space.
        let (db, path) = temp_db("secure-delete");
        let marker = "a-marker-that-must-go-7731";
        db.0.execute(
            "INSERT INTO reports (report_id, target_kind, target_id, reason, created_ms) VALUES ('r1', 'post', ?1, '', 1)",
            [marker],
        )
        .unwrap();
        db.0.execute_batch("PRAGMA wal_checkpoint(TRUNCATE);")
            .unwrap();
        db.0.execute("DELETE FROM reports WHERE report_id = 'r1'", [])
            .unwrap();
        db.0.execute_batch("PRAGMA wal_checkpoint(TRUNCATE);")
            .unwrap();
        let wal = path.with_extension("db-wal");
        for f in [path.clone(), wal] {
            let bytes = std::fs::read(&f).unwrap_or_default();
            assert!(
                !bytes.windows(marker.len()).any(|w| w == marker.as_bytes()),
                "the deleted value is still in {}",
                f.display()
            );
        }
        drop(db);
        let _ = std::fs::remove_file(path);
    }

    #[test]
    fn revealed_report_content_kept_by_an_older_server_is_emptied_at_start() {
        // Goals check 2026-11-25: the server no longer keeps it, and drops what it kept.
        let (db, path) = temp_db("revealed");
        db.0.execute(
            "INSERT INTO reports (report_id, target_kind, target_id, reason, revealed, created_ms)
             VALUES ('r1', 'message', 'm1', '', x'7768617420746865792077726f7465', 1)",
            [],
        )
        .unwrap();
        drop(db);
        let db = Db::open(&path).unwrap();
        let kept: i64 =
            db.0.query_row(
                "SELECT COUNT(*) FROM reports WHERE revealed IS NOT NULL",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(kept, 0);
        let reports: i64 =
            db.0.query_row("SELECT COUNT(*) FROM reports", [], |r| r.get(0))
                .unwrap();
        assert_eq!(reports, 1, "the report itself stays");
        drop(db);
        let _ = std::fs::remove_file(path);
    }

    #[test]
    fn layout_13_keys_profile_moderation_by_account_and_settles_reports_of_freed_names() {
        // Full review 2026-11-17: a database from layout 12 is moved over once.
        let (db, path) = temp_db("layout13");
        assert!(db.create_account("acc-pat", "pat", b"file", 1, 0).unwrap());
        assert!(db.create_account("acc-sam", "sam", b"file", 1, 0).unwrap());
        db.0.execute_batch(
            "INSERT INTO reports (report_id, reporter_id, target_kind, target_id, reason, created_ms) VALUES
               ('r1', 'acc-sam', 'profile', 'pat', '', 1), ('r2', 'acc-sam', 'profile', 'gone', '', 1);
             INSERT INTO mod_items (kind, item_id, owner_id, child_hold, updated_ms) VALUES ('profile', 'pat', 'acc-pat', 1, 0);
             INSERT INTO child_holds (kind, item_id, started_ms) VALUES ('profile', 'pat', 0);
             INSERT INTO held_evidence (kind, item_id, post_id, author_id, epoch, body, signature, created_ms, copied_ms)
               VALUES ('profile_avatar', 'pat', '', 'acc-pat', 0, x'01', x'', 0, 0);
             INSERT INTO notifications (account_id, kind, target, created_ms) VALUES ('acc-pat', 'hold_lapsed', 'profile:pat', 0);",
        )
        .unwrap();
        db.0.pragma_update(None, "user_version", 12).unwrap();
        drop(db);
        let db = Db::open(&path).unwrap();
        let one = |sql: &str| -> String { db.0.query_row(sql, [], |r| r.get(0)).unwrap() };
        assert_eq!(
            one("SELECT target_id FROM reports WHERE report_id = 'r1'"),
            "acc-pat"
        );
        assert_eq!(
            one("SELECT status FROM reports WHERE report_id = 'r2'"),
            "settled",
            "a name no account has any more"
        );
        assert_eq!(
            one("SELECT item_id FROM mod_items WHERE kind = 'profile'"),
            "acc-pat"
        );
        assert_eq!(
            one("SELECT item_id || ' ' || owner_id FROM child_holds"),
            "acc-pat acc-pat"
        );
        assert_eq!(one("SELECT item_id FROM held_evidence"), "acc-pat");
        assert_eq!(one("SELECT target FROM notifications"), "profile:acc-pat");
        drop(db);
        let _ = std::fs::remove_file(path);
    }

    #[test]
    fn the_layout_version_is_recorded() {
        let (db, path) = temp_db("version");
        let v: i64 =
            db.0.query_row("PRAGMA user_version", [], |r| r.get(0))
                .unwrap();
        assert_eq!(v, SCHEMA_VERSION);
        drop(db);
        let _ = std::fs::remove_file(path);
    }

    #[test]
    fn signing_a_device_out_ends_all_its_sessions_and_an_unbound_one_stops_spare_keys() {
        let (db, path) = temp_db("signout");
        assert!(db.create_account("acc", "maria", b"file", 1, 0).unwrap());
        let session = |hash: u8, fp: Option<&[u8]>| {
            db.0.execute(
                "INSERT INTO sessions (token_hash, account_id, created_ms, expires_ms, device_fp) VALUES (?1, 'acc', 1, 9999999999999, ?2)",
                params![vec![hash; 32], fp],
            )
            .unwrap();
        };
        let trusted = |fp: &[u8]| {
            db.0.execute(
                "INSERT INTO device_trust (account_id, device_fp) VALUES ('acc', ?1)",
                [fp],
            )
            .unwrap();
        };
        let id = |hash: u8| format!("{hash:02x}").repeat(16);
        let trust_left = || -> i64 {
            db.0.query_row("SELECT COUNT(*) FROM device_trust", [], |r| r.get(0))
                .unwrap()
        };
        // The tablet has two sessions under its key; the phone has one; a spare trusted key
        // (a phone whose own session was never tied to it) has none.
        session(0xa1, Some(b"tablet"));
        session(0xa2, Some(b"tablet"));
        session(0xb1, Some(b"phone"));
        session(0xc1, None);
        trusted(b"tablet");
        trusted(b"phone");
        trusted(b"spare");
        assert!(db.delete_device("acc", &id(0xa1)).unwrap());
        let left: i64 =
            db.0.query_row(
                "SELECT COUNT(*) FROM sessions WHERE device_fp = x'7461626c6574'",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(left, 0, "both of the tablet's sessions end");
        assert_eq!(trust_left(), 2);
        // Signing out the session tied to no key stops the spare key, never the phone's.
        assert!(db.delete_device("acc", &id(0xc1)).unwrap());
        let keys: Vec<Vec<u8>> =
            db.0.prepare("SELECT device_fp FROM device_trust")
                .unwrap()
                .query_map([], |r| r.get(0))
                .unwrap()
                .collect::<Result<_, _>>()
                .unwrap();
        assert_eq!(keys, vec![b"phone".to_vec()]);
        drop(db);
        let _ = std::fs::remove_file(path);
    }

    #[test]
    fn a_session_from_before_device_names_reads_as_unnamed() {
        let (db, path) = temp_db("legacy");
        assert!(db.create_account("acc", "maria", b"file", 1, 0).unwrap());
        // What an older database holds: a session with no name.
        db.put_session(&[1u8; 32], "acc", 1_000, 9_999_999, "", "password", None)
            .unwrap();
        db.put_session(
            &[2u8; 32],
            "acc",
            2_000,
            9_999_999,
            "Galaxy A13",
            "device",
            Some(&[7u8; 32]),
        )
        .unwrap();
        let names: Vec<String> = db
            .devices("acc")
            .unwrap()
            .into_iter()
            .map(|d| d.name)
            .collect();
        assert_eq!(names, ["Galaxy A13", "Unnamed device"], "newest first");
        // A session remembers how it was made and which device key it belongs to.
        let by_password = db.session(&[1u8; 32], 5_000).unwrap().unwrap();
        assert_eq!(
            (by_password.via.as_str(), by_password.device),
            ("password", None)
        );
        let by_device = db.session(&[2u8; 32], 5_000).unwrap().unwrap();
        assert_eq!(
            (by_device.via.as_str(), by_device.device),
            ("device", Some(vec![7u8; 32]))
        );
        drop(db);
        let _ = std::fs::remove_file(path);
    }

    #[test]
    fn an_older_sessions_table_gains_the_new_columns() {
        let path =
            std::env::temp_dir().join(format!("waypoint-db-test-{}-old.db", std::process::id()));
        let _ = std::fs::remove_file(&path);
        {
            let c = Connection::open(&path).unwrap();
            c.execute_batch(
                "CREATE TABLE accounts (account_id TEXT PRIMARY KEY, username TEXT NOT NULL UNIQUE,
                    password_file BLOB NOT NULL, kdf_version INTEGER NOT NULL, key_bundle BLOB,
                    created_ms INTEGER NOT NULL);
                 CREATE TABLE sessions (token_hash BLOB PRIMARY KEY, account_id TEXT NOT NULL,
                    created_ms INTEGER NOT NULL, expires_ms INTEGER NOT NULL);
                 INSERT INTO accounts VALUES ('acc', 'maria', x'00', 1, NULL, 0);
                 INSERT INTO sessions VALUES (x'0102030405060708090a0b0c0d0e0f1011121314', 'acc', 5, 9999999);",
            )
            .unwrap();
        }
        let db = Db::open(&path).unwrap();
        let d = db.devices("acc").unwrap();
        assert_eq!(d.len(), 1);
        assert_eq!(d[0].name, "Unnamed device");
        // An old session was made in a way nobody recorded: not by a device key.
        let token: Vec<u8> = (1u8..=20).collect();
        let old = db.session(&token, 10).unwrap().unwrap();
        assert_eq!((old.via.as_str(), old.device), ("", None));
        assert_eq!(d[0].id, "0102030405060708090a0b0c0d0e0f10");
        drop(db);
        let _ = std::fs::remove_file(path);
    }
}
