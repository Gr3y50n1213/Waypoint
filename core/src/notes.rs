//! **Sealed notes**: one account telling another something the server must not read or tie to the
//! sender (plan-d4-follows.md, D4.4): a follow request, an unfollow, or a mailbox ID handed over.
//!
//! A note is sent **without sign-in** to the recipient's inbox. The server sees only that someone
//! left something for that account. Inside, the note names its sender and is signed by the
//! sender's identity keys, so the recipient's phone knows who sent it and can drop anything that
//! does not check. The envelope around it is signed by a throwaway key made for this note alone,
//! so nothing outside names the sender.
//!
//! Every note carries the time it was sent and a random mailbox ID; phones drop notes that are
//! too old or that repeat a mailbox ID they have seen, so a node cannot replay an old request.

use crate::crypto::SecretKey;
use crate::envelope::{self, Scope};
use crate::identity::{Identity, PublicIdentity};
use serde::{Deserialize, Serialize};

/// The label inside the sender's signature on a note.
pub const NOTE_LABEL: &[u8] = b"waypoint note v1";
/// Notes older than this are dropped when opened (a year: people may not open Waypoint for
/// weeks, and replays are stopped by the times each phone keeps, not by this).
pub const MAX_AGE_MS: i64 = 365 * 24 * 3600 * 1000;
/// Notes from the future beyond this are dropped too (a skewed clock is allowed a day).
pub const MAX_AHEAD_MS: i64 = 24 * 3600 * 1000;
/// The largest sealed note a server keeps.
pub const MAX_SEALED: usize = 16 * 1024;

/// What a note says.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum Kind {
    /// "May I follow you? Leave your follower key under this mailbox."
    FollowRequest,
    /// "I no longer follow you."
    Unfollow,
    /// The move-over: "You follow me; from now on your follower key is under this mailbox."
    Mailbox,
}

/// A note as written, before sealing.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Note {
    pub kind: Kind,
    pub from_account: String,
    pub from_username: String,
    pub to_account: String,
    /// 64 hex characters: where the follower key is (or will be) left.
    pub mailbox: String,
    pub sent_ms: i64,
}

#[derive(Serialize, Deserialize)]
struct Signed {
    note: Note,
    signature: Vec<u8>,
}

#[derive(Serialize, Deserialize)]
struct Sealed {
    /// The throwaway key that signed the envelope (public half).
    throwaway: Vec<u8>,
    envelope: Vec<u8>,
    body: Vec<u8>,
}

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum NoteError {
    #[error("the note could not be opened")]
    Open,
    #[error("the note's signature does not check")]
    Signature,
    #[error("the note is too old, from the future, or not for this account")]
    Stale,
    #[error("random number generator failed")]
    Random,
}

/// A new random mailbox ID (64 hex characters).
pub fn new_mailbox() -> Result<String, NoteError> {
    let mut b = [0u8; 32];
    getrandom::fill(&mut b).map_err(|_| NoteError::Random)?;
    Ok(b.iter().map(|x| format!("{x:02x}")).collect())
}

/// Whether `m` is a mailbox ID's form.
pub fn valid_mailbox(m: &str) -> bool {
    m.len() == 64
        && m.bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

fn scope(to_account: &str) -> Scope<'_> {
    Scope {
        name: "inbox",
        epoch: 0,
        sender_account: "",
        recipient_account: to_account,
    }
}

fn signed_bytes(note: &Note) -> Vec<u8> {
    serde_json::to_vec(note).unwrap_or_default()
}

/// Writes, signs and seals a note to `recipient`.
pub fn seal(
    sender: &Identity,
    recipient: &PublicIdentity,
    note: &Note,
) -> Result<Vec<u8>, NoteError> {
    if !valid_mailbox(&note.mailbox) {
        return Err(NoteError::Open);
    }
    let signature = sender
        .sign(NOTE_LABEL, &signed_bytes(note))
        .map_err(|_| NoteError::Random)?;
    let plain = postcard::to_stdvec(&Signed {
        note: note.clone(),
        signature,
    })
    .map_err(|_| NoteError::Open)?;
    let throwaway = Identity::generate().map_err(|_| NoteError::Random)?;
    let key = envelope::new_group_key().map_err(|_| NoteError::Random)?;
    let sc = scope(&note.to_account);
    let env = envelope::seal_to(&throwaway, recipient, &sc, &key).map_err(|_| NoteError::Random)?;
    let body =
        envelope::seal_content(&key, "inbox", 0, "note", &plain).map_err(|_| NoteError::Random)?;
    let out = postcard::to_stdvec(&Sealed {
        throwaway: throwaway.public().as_bytes().to_vec(),
        envelope: env,
        body,
    })
    .map_err(|_| NoteError::Open)?;
    if out.len() > MAX_SEALED {
        return Err(NoteError::Open);
    }
    Ok(out)
}

/// Opens a note left for `me` (account `my_account`) and checks it is fresh and for this account.
/// Returns the note; checking the sender's signature needs their published keys: `check`.
pub fn open(
    me: &Identity,
    my_account: &str,
    sealed: &[u8],
    now_ms: i64,
) -> Result<(Note, Vec<u8>), NoteError> {
    if sealed.len() > MAX_SEALED {
        return Err(NoteError::Open);
    }
    let s: Sealed = postcard::from_bytes(sealed).map_err(|_| NoteError::Open)?;
    let throwaway = PublicIdentity::from_bytes(&s.throwaway).map_err(|_| NoteError::Open)?;
    let key: SecretKey = envelope::open_from(me, &throwaway, &scope(my_account), &s.envelope)
        .map_err(|_| NoteError::Open)?;
    let opened =
        envelope::open_content(&key, "inbox", 0, "note", &s.body).map_err(|_| NoteError::Open)?;
    let signed: Signed = postcard::from_bytes(&opened).map_err(|_| NoteError::Open)?;
    let n = &signed.note;
    // The sender's name must be a real username as written (it goes into a lookup), and the
    // account a plausible one: anything else is junk, dropped without a lookup.
    let name_ok = crate::account::normalize_username(&n.from_username).as_deref()
        == Some(n.from_username.as_str());
    let account_ok = !n.from_account.is_empty()
        && n.from_account.len() <= 64
        && n.from_account
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_');
    if n.to_account != my_account || !valid_mailbox(&n.mailbox) || !name_ok || !account_ok {
        return Err(NoteError::Stale);
    }
    // The time is the sender's word: any number at all.
    if now_ms.saturating_sub(n.sent_ms) > MAX_AGE_MS
        || n.sent_ms.saturating_sub(now_ms) > MAX_AHEAD_MS
    {
        return Err(NoteError::Stale);
    }
    Ok((signed.note, signed.signature))
}

/// Checks the sender's signature on an opened note against their published identity keys.
pub fn check(sender: &PublicIdentity, note: &Note, signature: &[u8]) -> Result<(), NoteError> {
    sender
        .verify(NOTE_LABEL, &signed_bytes(note), signature)
        .map_err(|_| NoteError::Signature)
}

/// The feed token for an owner's followers-only posts: from the newest follower key alone, so a
/// follower removed at a new epoch loses it, even for old posts (plan-d4-follows.md, review fix 7).
pub fn feed_token(newest_key: &SecretKey) -> [u8; 32] {
    let hk = hkdf::Hkdf::<sha2::Sha256>::new(None, newest_key.as_bytes());
    let mut out = [0u8; 32];
    // A 32-byte output is always allowed for SHA-256.
    let _ = hk.expand(b"waypoint feed token v1", &mut out);
    out
}

/// What the owner publishes for a feed token: its SHA-256, never the token.
pub fn token_hash(token: &[u8; 32]) -> [u8; 32] {
    use sha2::Digest;
    sha2::Sha256::digest(token).into()
}

/// The label of the owner's signature on a published token hash.
pub const TOKEN_LABEL: &[u8] = b"waypoint feed token v1";

/// What the owner signs when publishing a token hash: their account, the key epoch it came from,
/// and the hash.
pub fn token_message(owner_account: &str, epoch: u64, hash: &[u8; 32]) -> Vec<u8> {
    let mut m = Vec::new();
    for part in [owner_account.as_bytes(), &epoch.to_be_bytes(), &hash[..]] {
        m.extend_from_slice(&(part.len() as u32).to_be_bytes());
        m.extend_from_slice(part);
    }
    m
}

#[cfg(test)]
mod tests {
    use super::*;

    fn note(kind: Kind, to: &str, sent_ms: i64) -> Note {
        Note {
            kind,
            from_account: "acc-f".into(),
            from_username: "fern".into(),
            to_account: to.into(),
            mailbox: new_mailbox().unwrap(),
            sent_ms,
        }
    }

    #[test]
    fn a_note_whose_sender_name_is_not_a_username_is_dropped() {
        let fern = Identity::generate().unwrap();
        let olive = Identity::generate().unwrap();
        for bad in [
            " ".repeat(6000),
            "Fern".to_string(),
            "fe rn".to_string(),
            String::new(),
        ] {
            let mut n = note(Kind::FollowRequest, "acc-o", 1_000);
            n.from_username = bad;
            let sealed = seal(&fern, &olive.public(), &n).unwrap_or_default();
            assert!(open(&olive, "acc-o", &sealed, 2_000).is_err());
        }
    }

    #[test]
    fn a_note_with_an_impossible_time_is_stale_not_a_crash() {
        let fern = Identity::generate().unwrap();
        let olive = Identity::generate().unwrap();
        for sent in [i64::MIN, i64::MAX] {
            let n = note(Kind::FollowRequest, "acc-o", sent);
            let sealed = seal(&fern, &olive.public(), &n).unwrap();
            assert_eq!(
                open(&olive, "acc-o", &sealed, 2_000).unwrap_err(),
                NoteError::Stale
            );
        }
    }

    #[test]
    fn a_note_opens_only_for_its_recipient_and_its_sender_checks_out() {
        let fern = Identity::generate().unwrap();
        let olive = Identity::generate().unwrap();
        let n = note(Kind::FollowRequest, "acc-o", 1_000);
        let sealed = seal(&fern, &olive.public(), &n).unwrap();
        // Nothing outside names the sender.
        assert!(!sealed.windows(4).any(|w| w == b"fern"));
        let (got, sig) = open(&olive, "acc-o", &sealed, 2_000).unwrap();
        assert_eq!(got, n);
        assert!(check(&fern.public(), &got, &sig).is_ok());
        // Someone claiming to be fern with other keys does not check.
        assert_eq!(
            check(&Identity::generate().unwrap().public(), &got, &sig),
            Err(NoteError::Signature)
        );
        // Another account cannot open it, nor can olive under another account name.
        assert!(open(&fern, "acc-o", &sealed, 2_000).is_err());
        assert!(open(&olive, "acc-x", &sealed, 2_000).is_err());
    }

    #[test]
    fn old_or_far_future_notes_are_dropped() {
        let fern = Identity::generate().unwrap();
        let olive = Identity::generate().unwrap();
        let sealed = seal(&fern, &olive.public(), &note(Kind::Unfollow, "acc-o", 0)).unwrap();
        assert_eq!(
            open(&olive, "acc-o", &sealed, MAX_AGE_MS + 1).unwrap_err(),
            NoteError::Stale
        );
        let ahead = seal(
            &fern,
            &olive.public(),
            &note(Kind::Mailbox, "acc-o", MAX_AHEAD_MS + 10),
        )
        .unwrap();
        assert_eq!(
            open(&olive, "acc-o", &ahead, 0).unwrap_err(),
            NoteError::Stale
        );
    }

    #[test]
    fn garbage_is_an_error_not_a_crash_and_mailboxes_are_checked() {
        let olive = Identity::generate().unwrap();
        assert!(open(&olive, "acc-o", b"nonsense", 0).is_err());
        assert!(open(&olive, "acc-o", &vec![7u8; MAX_SEALED + 1], 0).is_err());
        let mut n = note(Kind::FollowRequest, "acc-o", 0);
        n.mailbox = "not hex".into();
        assert!(seal(&olive, &olive.public(), &n).is_err());
        assert!(valid_mailbox(&new_mailbox().unwrap()));
    }

    #[test]
    fn the_feed_token_follows_the_newest_key_and_only_its_hash_is_published() {
        let k1 = crate::envelope::new_group_key().unwrap();
        let k2 = crate::envelope::new_group_key().unwrap();
        let t1 = feed_token(&k1);
        assert_eq!(t1, feed_token(&k1));
        assert_ne!(t1, feed_token(&k2), "a new epoch gives a new token");
        assert_ne!(token_hash(&t1), t1);
        let owner = Identity::generate().unwrap();
        let m = token_message("acc-o", 2, &token_hash(&t1));
        let sig = owner.sign(TOKEN_LABEL, &m).unwrap();
        assert!(owner.public().verify(TOKEN_LABEL, &m, &sig).is_ok());
        assert!(owner
            .public()
            .verify(
                TOKEN_LABEL,
                &token_message("acc-o", 3, &token_hash(&t1)),
                &sig
            )
            .is_err());
    }
}
