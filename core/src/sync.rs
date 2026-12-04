//! End-to-end encrypted sync between a person's own devices (PLAN.md 4.3, docs/api/account-protocol.md).
//!
//! Every activity and route becomes one **blob**: its plain bytes are padded to a coarse size,
//! sealed with a fresh random **blob key**, and that key is sealed again under the account's
//! master key (the **wrapped key**). The server keeps both and can open neither. Each seal binds
//! the blob's kind and id, so the server cannot hand a device one blob in place of another.
//!
//! Blobs written now carry a header signed with the account's identity key (below, "signed
//! headers"), so a phone can tell when a server replays an older version or brings back a deleted
//! one, if it saw the newer one.

use crate::crypto::{self, CryptoError, SecretKey};
use crate::identity::{Identity, PublicIdentity};
use sha2::{Digest, Sha256};

/// What a blob holds. The words are part of the protocol and of the sealed context.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Activity,
    Route,
    /// A strength routine or an exercise of your own (Stage 5): small JSON, one item each.
    Strength,
    /// Who you follow and who follows you (plan-d4-follows.md): one item, merged entry by entry
    /// when it comes down rather than replacing what is here.
    Social,
    /// An activity's details (name, notes, sport, effort, sets), so a rename sends no track
    /// (plan-e2.md, part 2; details.rs). Its id is derived from the activity's.
    ActivityInfo,
    /// The privacy zones and automatic start areas (ADR 0032): one item, merged entry by entry
    /// like the follow list. Location data, so it follows the health backup choice.
    Places,
}

impl Kind {
    pub fn as_str(self) -> &'static str {
        match self {
            Kind::Activity => "activity",
            Kind::Route => "route",
            Kind::Strength => "strength",
            Kind::Social => "social",
            Kind::ActivityInfo => "activity_info",
            Kind::Places => "places",
        }
    }

    pub fn parse(s: &str) -> Option<Self> {
        match s {
            "activity" => Some(Kind::Activity),
            "route" => Some(Kind::Route),
            "strength" => Some(Kind::Strength),
            "social" => Some(Kind::Social),
            "activity_info" => Some(Kind::ActivityInfo),
            "places" => Some(Kind::Places),
            _ => None,
        }
    }
}

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum SyncError {
    /// Wrong master key, a blob meant for another id or kind, or tampered bytes. Not told apart.
    #[error("could not open the blob")]
    Open,
    #[error("blob format not recognised")]
    Format,
    #[error("random number generator failed")]
    Random,
    /// A header that is not signed by the account, is about another item, or does not match the
    /// bytes it came with.
    #[error("the blob's signature does not check")]
    Signature,
}

impl From<CryptoError> for SyncError {
    fn from(e: CryptoError) -> Self {
        match e {
            CryptoError::Random => SyncError::Random,
            _ => SyncError::Open,
        }
    }
}

/// A blob ready to upload.
pub struct Packed {
    pub wrapped_key: Vec<u8>,
    pub data: Vec<u8>,
}

const BLOB_V1: u8 = 1;
/// Plain bytes are padded to a multiple of this, so the server learns the size only roughly.
const SMALL_STEP: usize = 16 * 1024;
const LARGE_STEP: usize = 256 * 1024;
const LARGE_FROM: usize = 1024 * 1024;

/// The start of a compressed body (plan-e2.md, part 1). It sits inside the sealed, authenticated
/// bytes, so a server cannot add or remove it. Eleven 0xFF bytes can begin no stored item: the
/// postcard layouts read them as an overlong length and fail, and they are not JSON, so a phone
/// without this code refuses such an item instead of misreading it.
const COMPRESSED: &[u8] = b"\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xffWPZ1";

/// Larger than any real item (the server keeps blobs up to 16 MiB); inflating stops here.
const MAX_INFLATED: u64 = 32 * 1024 * 1024;

/// Whether this build writes compressed bodies. Reading came first (6d06ebe); a phone on an older
/// build skips such items and fetches them after its update (`sync_reread_v3`, plan-e2.md).
pub const WRITE_COMPRESSED: bool = true;

/// The body to seal: compressed when that is on and it saves space, else the plain bytes.
fn body_of(plain: &[u8], compress: bool) -> Vec<u8> {
    use std::io::Write;
    if !compress {
        return plain.to_vec();
    }
    let mut z =
        flate2::write::DeflateEncoder::new(COMPRESSED.to_vec(), flate2::Compression::default());
    if z.write_all(plain).is_err() {
        return plain.to_vec();
    }
    match z.finish() {
        Ok(out) if out.len() < plain.len() => out,
        _ => plain.to_vec(),
    }
}

/// The plain bytes of an opened body, inflated if it was compressed (never past MAX_INFLATED).
fn plain_of(body: Vec<u8>) -> Result<Vec<u8>, SyncError> {
    use std::io::Read;
    let Some(z) = body.strip_prefix(COMPRESSED) else {
        return Ok(body);
    };
    let mut out = Vec::new();
    flate2::read::DeflateDecoder::new(z)
        .take(MAX_INFLATED + 1)
        .read_to_end(&mut out)
        .map_err(|_| SyncError::Open)?;
    if out.len() as u64 > MAX_INFLATED {
        return Err(SyncError::Open);
    }
    Ok(out)
}

fn blob_context(kind: Kind, id: &str) -> Vec<u8> {
    format!("waypoint/blob/v1/{}/{id}", kind.as_str()).into_bytes()
}

fn key_context(kind: Kind, id: &str) -> Vec<u8> {
    format!("waypoint/blob-key/v1/{}/{id}", kind.as_str()).into_bytes()
}

/// Length first, then the bytes, then zeros up to the next step.
fn pad(plain: &[u8]) -> Vec<u8> {
    let framed = 4 + plain.len();
    let step = if framed < LARGE_FROM {
        SMALL_STEP
    } else {
        LARGE_STEP
    };
    let total = framed.div_ceil(step) * step;
    let mut out = Vec::with_capacity(total);
    out.extend_from_slice(&(plain.len() as u32).to_le_bytes());
    out.extend_from_slice(plain);
    out.resize(total, 0);
    out
}

fn unpad(padded: &[u8]) -> Result<Vec<u8>, SyncError> {
    let head: [u8; 4] = padded
        .get(..4)
        .and_then(|h| h.try_into().ok())
        .ok_or(SyncError::Format)?;
    let len = u32::from_le_bytes(head) as usize;
    padded
        .get(4..4 + len)
        .map(<[u8]>::to_vec)
        .ok_or(SyncError::Format)
}

/// Encrypts `plain` for upload as blob `id` of `kind`.
pub fn pack(master: &SecretKey, kind: Kind, id: &str, plain: &[u8]) -> Result<Packed, SyncError> {
    let blob_key = SecretKey::generate()?;
    let sealed = crypto::seal(
        &blob_key,
        &blob_context(kind, id),
        &pad(&body_of(plain, WRITE_COMPRESSED)),
    )?;
    let wrapped = crypto::seal(master, &key_context(kind, id), blob_key.as_bytes())?;
    let mut data = Vec::with_capacity(1 + sealed.len());
    data.push(BLOB_V1);
    data.extend_from_slice(&sealed);
    Ok(Packed {
        wrapped_key: wrapped,
        data,
    })
}

/// Decrypts a downloaded blob. Everything about it comes from an untrusted server, so any
/// mismatch is just `Open`.
pub fn unpack(
    master: &SecretKey,
    kind: Kind,
    id: &str,
    wrapped_key: &[u8],
    data: &[u8],
) -> Result<Vec<u8>, SyncError> {
    let sealed = sealed_part(data)?;
    let key_bytes = crypto::open(master, &key_context(kind, id), wrapped_key)?;
    let key: [u8; crypto::KEY_LEN] = key_bytes.try_into().map_err(|_| SyncError::Open)?;
    let padded = crypto::open(&SecretKey::from_bytes(key), &blob_context(kind, id), sealed)?;
    plain_of(unpad(&padded)?)
}

/// A fingerprint of an item's plain bytes, to tell whether it changed since it was last synced.
pub fn fingerprint(plain: &[u8]) -> [u8; 32] {
    Sha256::digest(plain).into()
}

/// What this phone remembers about an item it has synced: the server's version number and the
/// fingerprint of the bytes at that point.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SyncRecord {
    pub seq: i64,
    pub hash: [u8; 32],
}

/// What this phone has now for an item the server reports on.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct LocalView {
    /// Fingerprint of the local bytes, or None when the item is not on this phone.
    pub hash: Option<[u8; 32]>,
}

/// What to do about one change the server reports.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Action {
    /// Nothing: already known, or nothing to apply.
    Skip,
    /// Fetch it and write it here.
    Download,
    /// It was deleted elsewhere: delete it here too.
    DeleteLocal,
    /// Changed here and elsewhere: keep this phone's version, which replaces the other.
    KeepLocal,
}

/// Decides what to do with a change the server reports. The rules favour keeping what a person
/// did on this phone: an edit here beats a deletion elsewhere, a deletion here beats an edit
/// elsewhere, and when both sides edited, the later sync wins.
pub fn decide(
    remote_seq: i64,
    remote_deleted: bool,
    record: Option<SyncRecord>,
    local: LocalView,
) -> Action {
    // A record with seq 0 is one whose sending was forgotten (health backup turned off or on),
    // but its hash still tells an edit here from an untouched copy (full review 2026-11-17).
    // With the item gone here it is a deletion made while nothing was backed up: like any other
    // deletion here it goes out and wins, and the server's copy is not brought back (independent
    // review 2026-11-25, core L1).
    if record.is_some_and(|r| r.seq == remote_seq) {
        return Action::Skip; // our own upload, or a change already applied
    }
    let unchanged_here = match (record, local.hash) {
        (Some(r), Some(h)) => r.hash == h,
        _ => false,
    };
    match (remote_deleted, local.hash, record) {
        // Deleted elsewhere.
        (true, None, _) => Action::Skip,
        (true, Some(_), _) if unchanged_here => Action::DeleteLocal,
        (true, Some(_), _) => Action::KeepLocal,
        // Changed elsewhere.
        (false, None, None) => Action::Download,
        // Removed here and not yet reported: the deletion goes out and wins.
        (false, None, Some(_)) => Action::Skip,
        (false, Some(_), None) => Action::Download,
        (false, Some(_), Some(_)) if unchanged_here => Action::Download,
        (false, Some(_), Some(_)) => Action::KeepLocal,
    }
}

// ---- signed headers (plan-d2.md, D2.1) ----
//
// A blob written by an up-to-date phone starts with a header signed with the account's identity
// key: the account, kind and id, a per-item counter that goes up with every version, and the
// SHA-256 of the wrapped key and sealed bytes. A deletion is the same header with no body (a
// tombstone). The server and every phone of the account can check it, so no node can pass an old
// version off as the newest, or bring back a deleted item, to a phone that saw the newer one.
// Blobs from before (`BLOB_V1`) have no header: "made before signatures".

/// The label inside every header signature.
pub const HEADER_LABEL: &[u8] = b"waypoint blob header v1";
const BLOB_V2: u8 = 2;
/// A header and its signature are a few kilobytes (the signature is hybrid); anything larger is
/// not one.
const MAX_SIGNED_PART: usize = 16 * 1024;

/// What a header says about one version of an item.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct Header {
    pub account_id: String,
    pub kind: String,
    pub id: String,
    /// Goes up by at least one with every version, deletions included.
    pub counter: u64,
    /// SHA-256 of the wrapped key and the sealed bytes (`body_hash`); none for a deletion.
    pub body: Option<[u8; 32]>,
}

/// What a checked blob turned out to be.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Checked {
    /// Made before signatures: no header.
    Unsigned,
    /// Signed, with this counter.
    Signed(u64),
}

/// The SHA-256 of the wrapped key (length first) and the sealed bytes.
pub fn body_hash(wrapped_key: &[u8], sealed: &[u8]) -> [u8; 32] {
    let mut h = Sha256::new();
    h.update((wrapped_key.len() as u32).to_be_bytes());
    h.update(wrapped_key);
    h.update(sealed);
    h.finalize().into()
}

fn put_part(out: &mut Vec<u8>, part: &[u8]) {
    out.extend_from_slice(&(part.len() as u32).to_le_bytes());
    out.extend_from_slice(part);
}

fn take_part(b: &[u8]) -> Result<(&[u8], &[u8]), SyncError> {
    let len: [u8; 4] = b
        .get(..4)
        .and_then(|h| h.try_into().ok())
        .ok_or(SyncError::Format)?;
    let len = u32::from_le_bytes(len) as usize;
    if len > MAX_SIGNED_PART {
        return Err(SyncError::Format);
    }
    let part = b.get(4..4 + len).ok_or(SyncError::Format)?;
    Ok((part, &b[4 + len..]))
}

/// The header and signature, each length-first.
fn signed_part(identity: &Identity, header: &Header) -> Result<Vec<u8>, SyncError> {
    let h = postcard::to_stdvec(header).map_err(|_| SyncError::Format)?;
    let sig = identity
        .sign(HEADER_LABEL, &h)
        .map_err(|_| SyncError::Random)?;
    let mut out = Vec::with_capacity(8 + h.len() + sig.len());
    put_part(&mut out, &h);
    put_part(&mut out, &sig);
    Ok(out)
}

/// Reads a header and checks its signature and that it is about this account, kind and id.
/// Returns the header and what follows it.
fn read_signed<'a>(
    public: &PublicIdentity,
    account_id: &str,
    kind: Kind,
    id: &str,
    b: &'a [u8],
) -> Result<(Header, &'a [u8]), SyncError> {
    let (h, rest) = take_part(b)?;
    let (sig, rest) = take_part(rest)?;
    public
        .verify(HEADER_LABEL, h, sig)
        .map_err(|_| SyncError::Signature)?;
    let (header, extra): (Header, &[u8]) =
        postcard::take_from_bytes(h).map_err(|_| SyncError::Format)?;
    // Its fields and nothing more: a deletion's header is kept without counting against anyone.
    if !extra.is_empty() {
        return Err(SyncError::Format);
    }
    if header.account_id != account_id || header.kind != kind.as_str() || header.id != id {
        return Err(SyncError::Signature);
    }
    Ok((header, rest))
}

/// Encrypts `plain` for upload as version `counter` of blob `id`, with a signed header.
#[allow(clippy::too_many_arguments)]
pub fn pack_signed(
    master: &SecretKey,
    identity: &Identity,
    account_id: &str,
    kind: Kind,
    id: &str,
    counter: u64,
    plain: &[u8],
) -> Result<Packed, SyncError> {
    let blob_key = SecretKey::generate()?;
    let sealed = crypto::seal(
        &blob_key,
        &blob_context(kind, id),
        &pad(&body_of(plain, WRITE_COMPRESSED)),
    )?;
    let wrapped = crypto::seal(master, &key_context(kind, id), blob_key.as_bytes())?;
    let header = Header {
        account_id: account_id.to_string(),
        kind: kind.as_str().to_string(),
        id: id.to_string(),
        counter,
        body: Some(body_hash(&wrapped, &sealed)),
    };
    let signed = signed_part(identity, &header)?;
    let mut data = Vec::with_capacity(1 + signed.len() + sealed.len());
    data.push(BLOB_V2);
    data.extend_from_slice(&signed);
    data.extend_from_slice(&sealed);
    Ok(Packed {
        wrapped_key: wrapped,
        data,
    })
}

/// A signed deletion of blob `id`, as version `counter`.
pub fn tombstone(
    identity: &Identity,
    account_id: &str,
    kind: Kind,
    id: &str,
    counter: u64,
) -> Result<Vec<u8>, SyncError> {
    let header = Header {
        account_id: account_id.to_string(),
        kind: kind.as_str().to_string(),
        id: id.to_string(),
        counter,
        body: None,
    };
    signed_part(identity, &header)
}

/// Checks a blob's header against the account's identity keys: signed by them, about this item,
/// and matching the bytes. A blob from before signatures is `Unsigned`; what to do with that is
/// the caller's decision (refuse it once the item was seen signed).
pub fn check(
    public: &PublicIdentity,
    account_id: &str,
    kind: Kind,
    id: &str,
    wrapped_key: &[u8],
    data: &[u8],
) -> Result<Checked, SyncError> {
    let (&version, rest) = data.split_first().ok_or(SyncError::Format)?;
    match version {
        BLOB_V1 => Ok(Checked::Unsigned),
        BLOB_V2 => {
            let (header, sealed) = read_signed(public, account_id, kind, id, rest)?;
            if header.body != Some(body_hash(wrapped_key, sealed)) {
                return Err(SyncError::Signature);
            }
            Ok(Checked::Signed(header.counter))
        }
        _ => Err(SyncError::Format),
    }
}

/// Checks a signed deletion; gives its counter.
pub fn check_tombstone(
    public: &PublicIdentity,
    account_id: &str,
    kind: Kind,
    id: &str,
    bytes: &[u8],
) -> Result<u64, SyncError> {
    let (header, rest) = read_signed(public, account_id, kind, id, bytes)?;
    if header.body.is_some() || !rest.is_empty() {
        return Err(SyncError::Signature);
    }
    Ok(header.counter)
}

/// The sealed bytes of a blob, after its header if it has one (not checked here: `check` is).
fn sealed_part(data: &[u8]) -> Result<&[u8], SyncError> {
    let (&version, rest) = data.split_first().ok_or(SyncError::Format)?;
    match version {
        BLOB_V1 => Ok(rest),
        BLOB_V2 => {
            let (_, rest) = take_part(rest)?;
            let (_, rest) = take_part(rest)?;
            Ok(rest)
        }
        _ => Err(SyncError::Format),
    }
}

#[cfg(test)]
mod signed_tests {
    use super::*;

    fn master() -> SecretKey {
        SecretKey::from_bytes([7; 32])
    }

    #[test]
    fn a_signed_blob_checks_opens_and_tells_its_counter() {
        let me = Identity::generate().unwrap();
        let p = pack_signed(&master(), &me, "acc", Kind::Activity, "a1", 3, b"a run").unwrap();
        let got = check(
            &me.public(),
            "acc",
            Kind::Activity,
            "a1",
            &p.wrapped_key,
            &p.data,
        )
        .unwrap();
        assert_eq!(got, Checked::Signed(3));
        let plain = unpack(&master(), Kind::Activity, "a1", &p.wrapped_key, &p.data).unwrap();
        assert_eq!(plain, b"a run");
    }

    #[test]
    fn a_header_signed_by_someone_else_or_for_another_item_is_refused() {
        let me = Identity::generate().unwrap();
        let them = Identity::generate().unwrap();
        let p = pack_signed(&master(), &them, "acc", Kind::Route, "r1", 1, b"x").unwrap();
        let mine = me.public();
        assert_eq!(
            check(&mine, "acc", Kind::Route, "r1", &p.wrapped_key, &p.data),
            Err(SyncError::Signature)
        );
        let p = pack_signed(&master(), &me, "acc", Kind::Route, "r1", 1, b"x").unwrap();
        for (acc, kind, id) in [
            ("other", Kind::Route, "r1"),
            ("acc", Kind::Activity, "r1"),
            ("acc", Kind::Route, "r2"),
        ] {
            assert_eq!(
                check(&mine, acc, kind, id, &p.wrapped_key, &p.data),
                Err(SyncError::Signature)
            );
        }
    }

    /// The server keeps deletions for free, so a header holds its fields and nothing more.
    #[test]
    fn a_header_with_bytes_added_after_its_fields_is_refused_even_when_signed() {
        let me = Identity::generate().unwrap();
        let header = Header {
            account_id: "acc".into(),
            kind: Kind::Activity.as_str().into(),
            id: "a1".into(),
            counter: 2,
            body: None,
        };
        let build = |extra: usize| {
            let mut h = postcard::to_stdvec(&header).unwrap();
            h.resize(h.len() + extra, 0);
            let sig = me.sign(HEADER_LABEL, &h).unwrap();
            let mut out = Vec::new();
            put_part(&mut out, &h);
            put_part(&mut out, &sig);
            out
        };
        let check = |t: &[u8]| check_tombstone(&me.public(), "acc", Kind::Activity, "a1", t);
        assert_eq!(check(&build(0)), Ok(2));
        assert_eq!(check(&build(1)), Err(SyncError::Format));
        assert_eq!(check(&build(8_000)), Err(SyncError::Format));
    }

    #[test]
    fn swapping_the_body_or_the_key_under_a_good_header_is_refused() {
        let me = Identity::generate().unwrap();
        let old = pack_signed(&master(), &me, "acc", Kind::Activity, "a1", 1, b"old").unwrap();
        let new = pack_signed(&master(), &me, "acc", Kind::Activity, "a1", 2, b"new").unwrap();
        // New header, old sealed bytes: the body hash gives it away.
        let head_len = new.data.len() - sealed_part(&new.data).unwrap().len();
        let mut mixed = new.data[..head_len].to_vec();
        mixed.extend_from_slice(sealed_part(&old.data).unwrap());
        let mine = me.public();
        assert_eq!(
            check(&mine, "acc", Kind::Activity, "a1", &new.wrapped_key, &mixed),
            Err(SyncError::Signature)
        );
        assert_eq!(
            check(
                &mine,
                "acc",
                Kind::Activity,
                "a1",
                &old.wrapped_key,
                &new.data
            ),
            Err(SyncError::Signature)
        );
    }

    #[test]
    fn a_blob_from_before_signatures_still_opens_and_says_so() {
        let me = Identity::generate().unwrap();
        let p = pack(&master(), Kind::Strength, "s1", b"old").unwrap();
        assert_eq!(
            check(
                &me.public(),
                "acc",
                Kind::Strength,
                "s1",
                &p.wrapped_key,
                &p.data
            )
            .unwrap(),
            Checked::Unsigned
        );
        assert_eq!(
            unpack(&master(), Kind::Strength, "s1", &p.wrapped_key, &p.data).unwrap(),
            b"old"
        );
    }

    #[test]
    fn a_deletion_is_signed_and_cannot_pass_for_a_version_with_a_body() {
        let me = Identity::generate().unwrap();
        let t = tombstone(&me, "acc", Kind::Activity, "a1", 9).unwrap();
        assert_eq!(
            check_tombstone(&me.public(), "acc", Kind::Activity, "a1", &t).unwrap(),
            9
        );
        let them = Identity::generate().unwrap();
        assert_eq!(
            check_tombstone(&them.public(), "acc", Kind::Activity, "a1", &t),
            Err(SyncError::Signature)
        );
        assert_eq!(
            check_tombstone(&me.public(), "acc", Kind::Activity, "a2", &t),
            Err(SyncError::Signature)
        );
        // The header of a version with a body is not a deletion.
        let p = pack_signed(&master(), &me, "acc", Kind::Activity, "a1", 9, b"x").unwrap();
        let head = &p.data[1..p.data.len() - sealed_part(&p.data).unwrap().len()];
        assert_eq!(
            check_tombstone(&me.public(), "acc", Kind::Activity, "a1", head),
            Err(SyncError::Signature)
        );
    }

    #[test]
    fn garbage_headers_are_errors_not_crashes() {
        let me = Identity::generate().unwrap();
        for data in [
            vec![2u8],
            vec![2, 255, 255, 255, 255],
            vec![2, 3, 0, 0, 0, 1, 2],
            vec![9, 1, 2],
        ] {
            assert!(check(&me.public(), "acc", Kind::Activity, "a1", b"k", &data).is_err());
            assert!(unpack(&master(), Kind::Activity, "a1", b"k", &data).is_err());
        }
        assert!(check_tombstone(&me.public(), "acc", Kind::Activity, "a1", &[1, 0]).is_err());
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn key(n: u8) -> SecretKey {
        SecretKey::from_bytes([n; 32])
    }

    fn rec(seq: i64, h: u8) -> Option<SyncRecord> {
        Some(SyncRecord { seq, hash: [h; 32] })
    }

    fn here(h: u8) -> LocalView {
        LocalView {
            hash: Some([h; 32]),
        }
    }

    const NONE: LocalView = LocalView { hash: None };

    /// A blob as a phone that writes compressed bodies makes it.
    fn pack_compressed(m: &SecretKey, kind: Kind, id: &str, plain: &[u8]) -> Packed {
        let blob_key = SecretKey::generate().unwrap();
        let sealed = crypto::seal(
            &blob_key,
            &blob_context(kind, id),
            &pad(&body_of(plain, true)),
        )
        .unwrap();
        let wrapped = crypto::seal(m, &key_context(kind, id), blob_key.as_bytes()).unwrap();
        let mut data = vec![BLOB_V1];
        data.extend_from_slice(&sealed);
        Packed {
            wrapped_key: wrapped,
            data,
        }
    }

    #[test]
    fn a_compressed_body_opens_to_the_same_bytes_and_is_smaller() {
        let m = key(1);
        let track: Vec<u8> = (0..200_000u32)
            .flat_map(|i| (i / 7).to_le_bytes())
            .collect();
        let small = pack_compressed(&m, Kind::Activity, "abc", &track);
        assert!(
            small.data.len() * 2 < pad(&track).len(),
            "{} vs {}",
            small.data.len(),
            pad(&track).len()
        );
        assert_eq!(
            unpack(&m, Kind::Activity, "abc", &small.wrapped_key, &small.data).unwrap(),
            track
        );
        // Bytes that do not shrink are kept as they are.
        assert_eq!(body_of(b"tiny", true), b"tiny");
    }

    #[test]
    fn a_body_that_inflates_past_the_cap_does_not_open() {
        let m = key(1);
        let bomb = vec![0u8; (MAX_INFLATED + 1024) as usize];
        let p = pack_compressed(&m, Kind::Activity, "abc", &bomb);
        drop(bomb);
        assert_eq!(
            unpack(&m, Kind::Activity, "abc", &p.wrapped_key, &p.data),
            Err(SyncError::Open)
        );
    }

    #[test]
    fn a_phone_without_compression_refuses_a_compressed_item_rather_than_misreading_it() {
        let act = crate::model::Activity {
            name: "Morning run".into(),
            sport: crate::model::Sport::Run,
            points: (0..2000)
                .map(|i| crate::model::TrackPoint::new(i * 1000, 47.0 + i as f64 * 1e-5, 8.0))
                .collect(),
        };
        let plain =
            crate::store::encode_activity(&act, &crate::model::ActivityMeta::default()).unwrap();
        let body = body_of(&plain, true);
        assert!(body.starts_with(COMPRESSED));
        assert!(
            crate::store::decode_activity(&body).is_none(),
            "old readers see no activity in it"
        );
        assert!(crate::store::decode_route(&body).is_none());
        assert!(serde_json::from_slice::<serde_json::Value>(&body).is_err());
        assert_eq!(plain_of(body).unwrap(), plain);
    }

    #[test]
    fn a_blob_opens_with_the_master_key_and_gives_back_the_bytes() {
        let m = key(1);
        let p = pack(&m, Kind::Activity, "abc", b"hello track").unwrap();
        assert_eq!(
            unpack(&m, Kind::Activity, "abc", &p.wrapped_key, &p.data).unwrap(),
            b"hello track"
        );
    }

    #[test]
    fn empty_and_large_blobs_round_trip() {
        let m = key(1);
        for len in [
            0usize,
            1,
            4093,
            4096,
            16 * 1024,
            1_048_000,
            1_048_576,
            3_000_000,
        ] {
            let plain: Vec<u8> = (0..len).map(|i| (i % 251) as u8).collect();
            let p = pack(&m, Kind::Route, "r", &plain).unwrap();
            assert_eq!(
                unpack(&m, Kind::Route, "r", &p.wrapped_key, &p.data).unwrap(),
                plain,
                "{len}"
            );
        }
    }

    #[test]
    fn plain_bytes_do_not_appear_in_what_is_uploaded() {
        let m = key(1);
        let secret = b"a distinctive phrase 1a2b3c4d5e";
        let p = pack(&m, Kind::Activity, "abc", secret).unwrap();
        let has = |hay: &[u8]| hay.windows(secret.len()).any(|w| w == secret);
        assert!(!has(&p.data) && !has(&p.wrapped_key));
    }

    #[test]
    fn sizes_are_rounded_so_similar_blobs_look_alike() {
        let m = key(1);
        // Incompressible bytes, so the steps are seen as they are (compression is on).
        let noise = |n: usize| -> Vec<u8> {
            let mut x = 0x9e37_79b9u32;
            (0..n)
                .map(|_| {
                    x ^= x << 13;
                    x ^= x >> 17;
                    x ^= x << 5;
                    x as u8
                })
                .collect()
        };
        let len = |n: usize| pack(&m, Kind::Activity, "x", &noise(n)).unwrap().data.len();
        let one_step = len(0);
        assert_eq!(len(100), one_step);
        assert_eq!(len(9_000), one_step, "both fit one 16 KiB step");
        assert_eq!(len(SMALL_STEP - 4), one_step, "the last byte of the step");
        assert_eq!(
            len(SMALL_STEP - 3),
            one_step + SMALL_STEP,
            "one byte over moves up a step"
        );
        assert_eq!(len(20_000), one_step + SMALL_STEP);
        // Large blobs round to the larger step.
        let overhead = one_step - SMALL_STEP;
        assert_eq!((len(1_500_000) - overhead) % LARGE_STEP, 0);
    }

    #[test]
    fn every_blob_has_its_own_key() {
        let m = key(1);
        let a = pack(&m, Kind::Activity, "x", b"same").unwrap();
        let b = pack(&m, Kind::Activity, "x", b"same").unwrap();
        assert_ne!(a.wrapped_key, b.wrapped_key);
        assert_ne!(a.data, b.data);
    }

    #[test]
    fn a_blob_cannot_be_passed_off_as_another_id_or_kind() {
        let m = key(1);
        let p = pack(&m, Kind::Activity, "one", b"data").unwrap();
        assert_eq!(
            unpack(&m, Kind::Activity, "two", &p.wrapped_key, &p.data),
            Err(SyncError::Open)
        );
        assert_eq!(
            unpack(&m, Kind::Route, "one", &p.wrapped_key, &p.data),
            Err(SyncError::Open)
        );
    }

    #[test]
    fn the_wrong_master_key_or_tampering_fails_the_same_way() {
        let m = key(1);
        let p = pack(&m, Kind::Activity, "x", b"data").unwrap();
        assert_eq!(
            unpack(&key(2), Kind::Activity, "x", &p.wrapped_key, &p.data),
            Err(SyncError::Open)
        );
        let mut bad = p.data.clone();
        let last = bad.len() - 1;
        bad[last] ^= 1;
        assert_eq!(
            unpack(&m, Kind::Activity, "x", &p.wrapped_key, &bad),
            Err(SyncError::Open)
        );
        let mut bad_key = p.wrapped_key.clone();
        bad_key[0] ^= 1;
        assert_eq!(
            unpack(&m, Kind::Activity, "x", &bad_key, &p.data),
            Err(SyncError::Open)
        );
    }

    #[test]
    fn garbage_from_a_server_is_an_error_not_a_crash() {
        let m = key(1);
        for data in [&[][..], &[9u8][..], &[1u8][..], &[1u8, 2, 3][..]] {
            assert!(unpack(&m, Kind::Activity, "x", b"wk", data).is_err());
        }
        assert_eq!(unpad(&[]), Err(SyncError::Format));
        assert_eq!(unpad(&[255, 255, 255, 255, 1]), Err(SyncError::Format));
    }

    #[test]
    fn fingerprints_follow_content() {
        assert_eq!(fingerprint(b"a"), fingerprint(b"a"));
        assert_ne!(fingerprint(b"a"), fingerprint(b"b"));
    }

    #[test]
    fn our_own_upload_and_known_changes_are_skipped() {
        assert_eq!(decide(5, false, rec(5, 1), here(1)), Action::Skip);
        assert_eq!(decide(5, true, rec(5, 1), NONE), Action::Skip);
    }

    #[test]
    fn something_new_from_another_device_is_downloaded() {
        assert_eq!(decide(3, false, None, NONE), Action::Download);
        // The same id here with no history: take the server's.
        assert_eq!(decide(3, false, None, here(1)), Action::Download);
    }

    #[test]
    fn an_edit_elsewhere_replaces_an_unchanged_item_here() {
        assert_eq!(decide(6, false, rec(5, 1), here(1)), Action::Download);
    }

    #[test]
    fn edits_on_both_sides_keep_this_phones_version() {
        assert_eq!(decide(6, false, rec(5, 1), here(2)), Action::KeepLocal);
    }

    #[test]
    fn a_deletion_elsewhere_removes_an_unchanged_item_only() {
        assert_eq!(decide(6, true, rec(5, 1), here(1)), Action::DeleteLocal);
        assert_eq!(
            decide(6, true, rec(5, 1), here(2)),
            Action::KeepLocal,
            "an edit here beats a delete elsewhere"
        );
        assert_eq!(decide(6, true, None, NONE), Action::Skip);
        assert_eq!(decide(6, true, rec(5, 1), NONE), Action::Skip);
    }

    #[test]
    fn a_deletion_here_beats_an_edit_elsewhere() {
        assert_eq!(decide(6, false, rec(5, 1), NONE), Action::Skip);
    }

    /// A record forgotten when health backup was turned off or on (seq 0) keeps its hash
    /// (independent review of e78a3d9, 5a).
    #[test]
    fn a_forgotten_record_still_tells_a_deletion_and_an_edit_here_from_an_untouched_copy() {
        // Deleted here while nothing was backed up: the server's copy is not brought back.
        assert_eq!(decide(6, false, rec(0, 1), NONE), Action::Skip);
        // Untouched here: the other phone's copy comes down.
        assert_eq!(decide(6, false, rec(0, 1), here(1)), Action::Download);
        // Edited here: kept, and sent up as new.
        assert_eq!(decide(6, false, rec(0, 1), here(2)), Action::KeepLocal);
        // Deleted elsewhere, untouched here: removed here too.
        assert_eq!(decide(6, true, rec(0, 1), here(1)), Action::DeleteLocal);
    }
}
