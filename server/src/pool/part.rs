//! One part of a locked server backup, as a storage node keeps it (ADR 0035). A short readable
//! label (which copy, which part, of how many) followed by that part of the packed backup, locked
//! with the owner's backup key. The label is bound into the lock, so a part cannot be passed off
//! as another copy's or another place's, and a wrong or altered part does not open.
//!
//! A copy's name is a number that only goes up (the time it was made, or more if an earlier copy
//! was made while a clock ran ahead) and a random tail: names sort in the order the copies were
//! made, and no two copies share one, so parts of two copies never mix.

use waypoint_core::crypto::{self, CryptoError, SecretKey};

/// Bytes of the packed backup in each part (the last may be shorter).
pub const PART_BYTES: usize = 8 << 20;
/// The longest a label is.
pub const HEAD_MOST: usize = 96;
/// The largest part with its label and lock.
pub const PIECE_MOST: usize = PART_BYTES + HEAD_MOST + 64;
/// The most parts one copy may have (2 GiB, the off-site limit, with room to spare).
pub const MOST_PARTS: u32 = 4096;

const MAGIC: &[u8] = b"WPPART1\n";
const ORDER_DIGITS: usize = 13;
const TAIL_BYTES: usize = 8;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Label {
    /// The copy's name, which says its place in the order of copies.
    pub name: String,
    pub part: u32,
    pub parts: u32,
}

fn hex(b: u8) -> bool {
    b.is_ascii_digit() || (b'a'..=b'f').contains(&b)
}

/// A new name for the copy numbered `order`. None when the number cannot be written in a name or
/// there are no random numbers.
pub fn copy_name(order: i64) -> Option<String> {
    let mut random = [0u8; TAIL_BYTES];
    getrandom::fill(&mut random).ok()?;
    let tail: String = random.iter().map(|b| format!("{b:02x}")).collect();
    let name = format!("{order:0width$}-{tail}", width = ORDER_DIGITS);
    order_of(&name).map(|_| name)
}

/// The number in the copy name `name`. None unless it is exactly a copy's name: names are used as
/// folder names, so nothing else passes.
pub fn order_of(name: &str) -> Option<i64> {
    let (order, tail) = name.split_once('-')?;
    let sound = order.len() == ORDER_DIGITS
        && order.bytes().all(|b| b.is_ascii_digit())
        && tail.len() == 2 * TAIL_BYTES
        && tail.bytes().all(hex);
    sound.then(|| order.parse().ok()).flatten()
}

fn context(label: &Label) -> Vec<u8> {
    format!(
        "waypoint/v1/pool-part/{}/{}/{}",
        label.name, label.part, label.parts
    )
    .into_bytes()
}

/// The part as it is kept.
pub fn lock(key: &SecretKey, label: &Label, bytes: &[u8]) -> Result<Vec<u8>, CryptoError> {
    let mut out = MAGIC.to_vec();
    out.push(label.name.len() as u8);
    out.extend_from_slice(label.name.as_bytes());
    out.extend_from_slice(&label.part.to_be_bytes());
    out.extend_from_slice(&label.parts.to_be_bytes());
    out.extend(crypto::seal(key, &context(label), bytes)?);
    Ok(out)
}

/// The label of a part (or of its first `HEAD_MOST` bytes) and the locked bytes after it. None
/// unless it is a well-formed label.
pub fn read_label(piece: &[u8]) -> Option<(Label, &[u8])> {
    let rest = piece.strip_prefix(MAGIC)?;
    let (&n, rest) = rest.split_first()?;
    let (name, rest) = rest.split_at_checked(n as usize)?;
    let (part, rest) = rest.split_at_checked(4)?;
    let (parts, rest) = rest.split_at_checked(4)?;
    let label = Label {
        name: std::str::from_utf8(name).ok()?.to_string(),
        part: u32::from_be_bytes(part.try_into().ok()?),
        parts: u32::from_be_bytes(parts.try_into().ok()?),
    };
    let sound =
        order_of(&label.name).is_some() && label.part < label.parts && label.parts <= MOST_PARTS;
    sound.then_some((label, rest))
}

/// Opens a part with the backup key. None when it is not a part this key locked, as labelled.
pub fn unlock(key: &SecretKey, piece: &[u8]) -> Option<(Label, Vec<u8>)> {
    let (label, sealed) = read_label(piece)?;
    let bytes = crypto::open(key, &context(&label), sealed).ok()?;
    Some((label, bytes))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn label(part: u32) -> Label {
        Label {
            name: "1800000000000-0123456789abcdef".into(),
            part,
            parts: 3,
        }
    }

    #[test]
    fn a_part_opens_only_with_its_key_and_as_labelled() {
        let key = SecretKey::from_bytes([5; 32]);
        let piece = lock(&key, &label(1), b"some of a backup").unwrap();
        assert!(!piece.windows(8).any(|w| w == b"a backup"), "locked");
        assert_eq!(
            unlock(&key, &piece),
            Some((label(1), b"some of a backup".to_vec()))
        );
        assert_eq!(
            read_label(&piece[..HEAD_MOST.min(piece.len())]).unwrap().0,
            label(1)
        );
        assert!(unlock(&SecretKey::from_bytes([6; 32]), &piece).is_none());
        // Every byte matters: the label as much as the contents.
        for i in 0..piece.len() {
            let mut changed = piece.clone();
            changed[i] ^= 1;
            assert!(unlock(&key, &changed).is_none(), "byte {i}");
        }
        assert!(unlock(&key, &piece[..piece.len() - 1]).is_none());
    }

    #[test]
    fn a_label_cannot_name_a_path_or_a_part_past_the_end() {
        let key = SecretKey::from_bytes([5; 32]);
        for name in [
            "",
            "../x",
            ".hidden",
            "1800000000000",
            "1800000000000-0123456789ABCDEF",
            "180000000000-0123456789abcdef",
            "1800000000000-0123456789abcde/",
            "1800000000000-0123456789abcdef0",
            "waypoint-backup-2026-12-02.wpbk",
        ] {
            let l = Label {
                name: name.into(),
                part: 0,
                parts: 1,
            };
            assert!(
                read_label(&lock(&key, &l, b"x").unwrap()).is_none(),
                "{name}"
            );
        }
        for (part, parts) in [(1, 1), (0, 0), (0, MOST_PARTS + 1)] {
            let l = Label {
                part,
                parts,
                ..label(0)
            };
            assert!(read_label(&lock(&key, &l, b"x").unwrap()).is_none());
        }
        assert!(read_label(b"junk").is_none());
    }

    #[test]
    fn copy_names_sort_by_their_number_and_never_repeat() {
        let first = copy_name(1_800_000_000_000).unwrap();
        let again = copy_name(1_800_000_000_000).unwrap();
        let later = copy_name(1_800_000_000_001).unwrap();
        assert_ne!(first, again);
        assert_eq!(order_of(&first), Some(1_800_000_000_000));
        assert!(later > first && later > again);
        assert!(copy_name(5).unwrap() < first, "padded, so it still sorts");
        assert_eq!(copy_name(-1), None);
        assert_eq!(copy_name(10_000_000_000_000), None);
    }
}
