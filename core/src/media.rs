//! Photos and videos in posts. Each item gets its own fresh random key and is sealed with
//! `crypto::seal` (XChaCha20-Poly1305), bound to the item's id, so a sealed file cannot be
//! passed off as another item. The key travels inside the post body, which is itself sealed for
//! the post's audience (or public, as its owner chose), so whoever can read the post can open
//! its media and nobody else can, the server included. No new primitives.

use crate::crypto::{self, CryptoError, SecretKey, KEY_LEN};

/// Largest item the phone will seal: a minute of 720p video with room to spare.
pub const MAX_ITEM: usize = 64 * 1024 * 1024;

/// An item padded to a size step first, under its own label.
fn padded_context(item_id: &str) -> Vec<u8> {
    let mut c = b"padded/".to_vec();
    c.extend_from_slice(&context(item_id));
    c
}

fn context(item_id: &str) -> Vec<u8> {
    format!("waypoint media v1 {item_id}").into_bytes()
}

#[derive(Debug, PartialEq, Eq)]
pub enum MediaError {
    TooLarge,
    BadId,
    BadKey,
    Crypto,
    NotAVideo,
}

impl std::fmt::Display for MediaError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(match self {
            MediaError::TooLarge => "media_too_large",
            MediaError::BadId => "bad_media_id",
            MediaError::BadKey => "bad_media_key",
            MediaError::Crypto => "media_unreadable",
            MediaError::NotAVideo => "not_a_video",
        })
    }
}

impl From<CryptoError> for MediaError {
    fn from(_: CryptoError) -> Self {
        MediaError::Crypto
    }
}

/// A media id is 32 lowercase hex characters, like post ids.
pub fn valid_id(id: &str) -> bool {
    id.len() == 32
        && id
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

/// Seals one item under a new random key. Returns the key and the sealed bytes.
pub fn seal(item_id: &str, plain: &[u8]) -> Result<(SecretKey, Vec<u8>), MediaError> {
    if !valid_id(item_id) {
        return Err(MediaError::BadId);
    }
    if plain.len() > MAX_ITEM {
        return Err(MediaError::TooLarge);
    }
    let key = SecretKey::generate()?;
    let sealed = crypto::seal(&key, &padded_context(item_id), &crypto::pad(plain))?;
    Ok((key, sealed))
}

/// Opens an item with the key from its post.
pub fn open(item_id: &str, key: &[u8], sealed: &[u8]) -> Result<Vec<u8>, MediaError> {
    if !valid_id(item_id) {
        return Err(MediaError::BadId);
    }
    if sealed.len() > crypto::padded_len(MAX_ITEM + 4) + 64 {
        return Err(MediaError::TooLarge);
    }
    let key: [u8; KEY_LEN] = key.try_into().map_err(|_| MediaError::BadKey)?;
    let key = SecretKey::from_bytes(key);
    // Padded (sealed by this version), else as sealed before padding existed.
    if let Ok(padded) = crypto::open(&key, &padded_context(item_id), sealed) {
        return Ok(crypto::unpad(&padded)?);
    }
    Ok(crypto::open(&key, &context(item_id), sealed)?)
}

/// What [scrub_mp4] blanked: boxes of personal data and time stamps.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct Scrubbed {
    /// User data, metadata and vendor boxes (location, camera make and model, dates, XMP).
    pub boxes: usize,
    /// Creation and change times in the movie, track and media headers.
    pub times: usize,
}

/// Removes personal details from an MP4 or MOV file in place, without moving anything: user
/// data (`udta`, where phones write the location as `©xyz` and the camera model),
/// metadata (`meta`), and vendor boxes (`uuid`, used for XMP) become `free` boxes full of
/// zeros, and the creation and change times in the movie, track and media headers become zero.
/// The picture and sound data and every offset stay exactly as they were, so the file plays
/// the same. A file this does not understand is refused rather than sent as it is.
pub fn scrub_mp4(buf: &mut [u8]) -> Result<Scrubbed, MediaError> {
    let mut out = Scrubbed::default();
    walk(buf, 0, buf.len(), 0, &mut out)?;
    Ok(out)
}

const BLANK: &[&[u8; 4]] = &[b"udta", b"meta", b"uuid", b"XMP_"];
const CONTAINERS: &[&[u8; 4]] = &[
    b"moov", b"trak", b"mdia", b"minf", b"stbl", b"edts", b"dinf",
];
const HEADERS: &[&[u8; 4]] = &[b"mvhd", b"tkhd", b"mdhd"];

fn be32(b: &[u8], at: usize) -> Option<u64> {
    b.get(at..at + 4)
        .map(|x| u32::from_be_bytes([x[0], x[1], x[2], x[3]]) as u64)
}

fn walk(
    buf: &mut [u8],
    start: usize,
    end: usize,
    depth: usize,
    out: &mut Scrubbed,
) -> Result<(), MediaError> {
    if depth > 8 {
        return Err(MediaError::NotAVideo);
    }
    let mut at = start;
    while at < end {
        if end - at < 8 {
            return Err(MediaError::NotAVideo);
        }
        let small = be32(buf, at).ok_or(MediaError::NotAVideo)?;
        let kind: [u8; 4] = buf[at + 4..at + 8]
            .try_into()
            .map_err(|_| MediaError::NotAVideo)?;
        let (header, size) = match small {
            0 => (8, (end - at) as u64),
            1 => {
                let hi = be32(buf, at + 8).ok_or(MediaError::NotAVideo)?;
                let lo = be32(buf, at + 12).ok_or(MediaError::NotAVideo)?;
                (16, (hi << 32) | lo)
            }
            n => (8, n),
        };
        if size < header as u64 || size > (end - at) as u64 {
            return Err(MediaError::NotAVideo);
        }
        let size = size as usize;
        let body = at + header;
        let stop = at + size;
        if BLANK.iter().any(|b| **b == kind) {
            // Keep the size; make it padding that every player skips.
            buf[at + 4..at + 8].copy_from_slice(b"free");
            buf[body..stop].fill(0);
            out.boxes += 1;
        } else if CONTAINERS.iter().any(|b| **b == kind) {
            walk(buf, body, stop, depth + 1, out)?;
        } else if HEADERS.iter().any(|b| **b == kind) {
            let version = *buf.get(body).ok_or(MediaError::NotAVideo)?;
            let width = if version == 1 { 8 } else { 4 };
            let times = body + 4..body + 4 + 2 * width;
            if times.end > stop {
                return Err(MediaError::NotAVideo);
            }
            buf[times].fill(0);
            out.times += 1;
        }
        at = stop;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn media_is_padded_and_media_sealed_before_padding_still_opens() {
        let id = "a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6";
        let (key, sealed) = seal(id, b"jpeg bytes").unwrap();
        assert_eq!(sealed.len(), crypto::padded_len(4 + 10) + 1 + 24 + 16);
        assert_eq!(open(id, key.as_bytes(), &sealed).unwrap(), b"jpeg bytes");
        let old = crypto::seal(&key, &context(id), b"older").unwrap();
        assert_eq!(open(id, key.as_bytes(), &old).unwrap(), b"older");
    }

    const A: &str = "0123456789abcdef0123456789abcdef";
    const B: &str = "fedcba9876543210fedcba9876543210";

    #[test]
    fn round_trip() {
        let (k, s) = seal(A, b"a photo").unwrap();
        assert_ne!(&s[..], b"a photo");
        assert_eq!(open(A, k.as_bytes(), &s).unwrap(), b"a photo");
    }

    #[test]
    fn each_item_gets_its_own_key() {
        let (k1, s1) = seal(A, b"same").unwrap();
        let (k2, s2) = seal(A, b"same").unwrap();
        assert_ne!(k1.as_bytes(), k2.as_bytes());
        assert_ne!(s1, s2);
    }

    #[test]
    fn bound_to_its_id() {
        let (k, s) = seal(A, b"a photo").unwrap();
        assert_eq!(open(B, k.as_bytes(), &s), Err(MediaError::Crypto));
    }

    #[test]
    fn tampering_and_wrong_keys_are_refused() {
        let (k, mut s) = seal(A, b"a photo").unwrap();
        let (other, _) = seal(A, b"x").unwrap();
        assert_eq!(open(A, other.as_bytes(), &s), Err(MediaError::Crypto));
        assert_eq!(open(A, &[1, 2, 3], &s), Err(MediaError::BadKey));
        let last = s.len() - 1;
        s[last] ^= 1;
        assert_eq!(open(A, k.as_bytes(), &s), Err(MediaError::Crypto));
    }

    fn mp4_box(kind: &[u8; 4], body: &[u8]) -> Vec<u8> {
        let mut v = ((body.len() + 8) as u32).to_be_bytes().to_vec();
        v.extend_from_slice(kind);
        v.extend_from_slice(body);
        v
    }

    fn header(kind: &[u8; 4], version: u8) -> Vec<u8> {
        let width = if version == 1 { 8 } else { 4 };
        let mut body = vec![version, 0, 0, 0];
        body.extend(std::iter::repeat_n(0xAB, 2 * width)); // creation and change times
        body.extend_from_slice(&[1, 2, 3, 4]); // what follows is kept
        mp4_box(kind, &body)
    }

    fn phone_video() -> Vec<u8> {
        let location = mp4_box(b"\xA9xyz", b"+48.6059+002.0167/");
        let model = mp4_box(b"\xA9mod", b"SM-A135U");
        let udta = mp4_box(b"udta", &[location, model].concat());
        let mdia = mp4_box(
            b"mdia",
            &[header(b"mdhd", 0), mp4_box(b"hdlr", b"vide")].concat(),
        );
        let trak = mp4_box(
            b"trak",
            &[header(b"tkhd", 1), mdia, mp4_box(b"meta", b"camera data")].concat(),
        );
        let moov = mp4_box(b"moov", &[header(b"mvhd", 0), trak, udta].concat());
        let xmp = mp4_box(b"uuid", b"<x:xmpmeta>GPS</x:xmpmeta>");
        [
            mp4_box(b"ftyp", b"isom"),
            moov,
            xmp,
            mp4_box(b"mdat", b"PICTURE AND SOUND"),
        ]
        .concat()
    }

    #[test]
    fn a_phone_video_loses_its_location_camera_and_times_and_keeps_its_pictures() {
        let original = phone_video();
        let mut v = original.clone();
        let r = scrub_mp4(&mut v).unwrap();
        assert_eq!(r, Scrubbed { boxes: 3, times: 3 });
        assert_eq!(v.len(), original.len(), "nothing moves");
        let has = |needle: &[u8]| v.windows(needle.len()).any(|w| w == needle);
        for gone in [
            &b"48.6059"[..],
            b"SM-A135U",
            b"camera data",
            b"GPS",
            b"\xA9xyz",
            b"udta",
            b"uuid",
        ] {
            assert!(
                !has(gone),
                "{:?} is still there",
                String::from_utf8_lossy(gone)
            );
        }
        assert!(has(b"PICTURE AND SOUND"));
        assert!(has(&[1, 2, 3, 4]), "the rest of each header is kept");
        assert!(!has(&[0xAB, 0xAB, 0xAB, 0xAB]), "times are cleared");
        // Doing it again finds nothing more to remove.
        let again = scrub_mp4(&mut v).unwrap();
        assert_eq!(again.boxes, 0);
    }

    #[test]
    fn damaged_files_are_refused() {
        let mut v = phone_video();
        v.truncate(v.len() - 5);
        assert_eq!(scrub_mp4(&mut v), Err(MediaError::NotAVideo));
        let mut junk = b"not a video at all".to_vec();
        assert_eq!(scrub_mp4(&mut junk), Err(MediaError::NotAVideo));
    }

    #[test]
    fn ids_are_checked() {
        assert_eq!(seal("short", b"x").unwrap_err(), MediaError::BadId);
        assert_eq!(
            seal("0123456789ABCDEF0123456789ABCDEF", b"x").unwrap_err(),
            MediaError::BadId
        );
    }
}
