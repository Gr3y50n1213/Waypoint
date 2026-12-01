//! The exact bytes an account signs for each kind of item it publishes, so the phone that signs
//! and the server (or another phone) that checks always agree. Every message starts with its own
//! label (inside `Identity::sign`), and every field is length-prefixed, so no item can be passed
//! off as another kind or have its fields shifted.

use sha2::{Digest, Sha256};

pub const POST_LABEL: &[u8] = b"waypoint post v1";
pub const COMMENT_LABEL: &[u8] = b"waypoint comment v1";
pub const EFFORT_LABEL: &[u8] = b"waypoint segment effort v1";
pub const ENTRY_LABEL: &[u8] = b"waypoint challenge entry v1";
pub const MESSAGE_LABEL: &[u8] = b"waypoint message v1";
// Owner signatures on what others copy and follow (plan-d2.md, D2.2).
pub const SEGMENT_LABEL: &[u8] = b"waypoint segment v1";
pub const ROUTE_LABEL: &[u8] = b"waypoint public route v1";
pub const CHALLENGE_LABEL: &[u8] = b"waypoint challenge v1";
pub const EVENT_LABEL: &[u8] = b"waypoint event v1";
// Versions and deletions (plan-d2.md, D2.3).
pub const VERSION_LABEL: &[u8] = b"waypoint item version v1";
pub const DELETE_LABEL: &[u8] = b"waypoint delete v1";
// Moderation (plan-d2.md, D2.4).
pub const VERDICT_LABEL: &[u8] = b"waypoint verdict v1";

fn message(parts: &[&[u8]]) -> Vec<u8> {
    let mut m = Vec::new();
    for p in parts {
        m.extend_from_slice(&(p.len() as u32).to_be_bytes());
        m.extend_from_slice(p);
    }
    m
}

fn digest(body: &[u8]) -> [u8; 32] {
    Sha256::digest(body).into()
}

/// A post: its id, kind, audience, key epoch and the SHA-256 of its body (sealed or plain).
pub fn post(post_id: &str, kind: &str, audience: &str, epoch: u64, body: &[u8]) -> Vec<u8> {
    message(&[
        post_id.as_bytes(),
        kind.as_bytes(),
        audience.as_bytes(),
        &epoch.to_be_bytes(),
        &digest(body),
    ])
}

/// A comment on a post.
pub fn comment(comment_id: &str, post_id: &str, epoch: u64, body: &[u8]) -> Vec<u8> {
    message(&[
        comment_id.as_bytes(),
        post_id.as_bytes(),
        &epoch.to_be_bytes(),
        &digest(body),
    ])
}

/// A message in a conversation.
pub fn chat_message(message_id: &str, conversation_id: &str, epoch: u64, body: &[u8]) -> Vec<u8> {
    message(&[
        message_id.as_bytes(),
        conversation_id.as_bytes(),
        &epoch.to_be_bytes(),
        &digest(body),
    ])
}

/// A published segment effort: only the time and the day, never the track (PLAN.md 5).
pub fn effort(effort_id: &str, segment_id: &str, elapsed_ms: u64, day: &str) -> Vec<u8> {
    message(&[
        effort_id.as_bytes(),
        segment_id.as_bytes(),
        &elapsed_ms.to_be_bytes(),
        day.as_bytes(),
    ])
}

/// Progress in a challenge.
pub fn challenge_entry(challenge_id: &str, value: u64, updated_ms: u64) -> Vec<u8> {
    message(&[
        challenge_id.as_bytes(),
        &value.to_be_bytes(),
        &updated_ms.to_be_bytes(),
    ])
}

/// A line's points, exactly: each latitude and longitude as its 64-bit IEEE value, big-endian.
/// The phone and the server both read the same JSON numbers, so they agree to the bit.
pub fn points_digest(points: &[[f64; 2]]) -> [u8; 32] {
    let mut h = Sha256::new();
    h.update((points.len() as u64).to_be_bytes());
    for [lat, lon] in points {
        h.update(lat.to_bits().to_be_bytes());
        h.update(lon.to_bits().to_be_bytes());
    }
    h.finalize().into()
}

/// A segment: its id, name, sport and line.
pub fn segment(segment_id: &str, name: &str, sport: &str, points: &[[f64; 2]]) -> Vec<u8> {
    message(&[
        segment_id.as_bytes(),
        name.as_bytes(),
        sport.as_bytes(),
        &points_digest(points),
    ])
}

/// A shared route: its id, name, sport, the file others download, and its line.
pub fn public_route(
    route_id: &str,
    name: &str,
    sport: &str,
    body: &[u8],
    points: &[[f64; 2]],
) -> Vec<u8> {
    message(&[
        route_id.as_bytes(),
        name.as_bytes(),
        sport.as_bytes(),
        &digest(body),
        &points_digest(points),
    ])
}

/// A challenge: everything that sets it. A private club's title is sealed; then the sealed bytes
/// and their key epoch are signed instead of the title.
#[allow(clippy::too_many_arguments)]
pub fn challenge(
    challenge_id: &str,
    title: &str,
    title_sealed: &[u8],
    title_epoch: u64,
    kind: &str,
    sport: &str,
    target: i64,
    starts_ms: i64,
    ends_ms: i64,
    club_id: &str,
) -> Vec<u8> {
    message(&[
        challenge_id.as_bytes(),
        title.as_bytes(),
        &digest(title_sealed),
        &title_epoch.to_be_bytes(),
        kind.as_bytes(),
        sport.as_bytes(),
        &target.to_be_bytes(),
        &starts_ms.to_be_bytes(),
        &ends_ms.to_be_bytes(),
        club_id.as_bytes(),
    ])
}

/// One version of an event, signed by whoever wrote it (its owner, or an admin of its club).
pub fn event(
    event_id: &str,
    audience: &str,
    epoch: u64,
    starts_ms: i64,
    ends_ms: i64,
    body: &[u8],
) -> Vec<u8> {
    message(&[
        event_id.as_bytes(),
        audience.as_bytes(),
        &epoch.to_be_bytes(),
        &starts_ms.to_be_bytes(),
        &ends_ms.to_be_bytes(),
        &digest(body),
    ])
}

/// A version stamp: which version of an item this is, bound to the item's own signed message
/// (`item` is that message, as `post`, `segment` and the rest build it). It travels beside the
/// item's own signature, so apps that only check that one keep working. `parent` is the post of a
/// comment or the segment of an effort, else empty.
pub fn version_stamp(
    kind: &str,
    item_id: &str,
    parent: &str,
    version: u64,
    item: &[u8],
) -> Vec<u8> {
    message(&[
        kind.as_bytes(),
        item_id.as_bytes(),
        parent.as_bytes(),
        &version.to_be_bytes(),
        &digest(item),
    ])
}

/// A signed deletion: this item is gone as of `version`. Kept after the item goes, so no older
/// version can come back.
pub fn deletion(kind: &str, item_id: &str, parent: &str, version: u64) -> Vec<u8> {
    message(&[
        kind.as_bytes(),
        item_id.as_bytes(),
        parent.as_bytes(),
        &version.to_be_bytes(),
    ])
}

/// A moderation verdict, signed by a node with the moderation role: this item is hidden (or shown
/// again) as of `version`. A plain flag could be flipped by any node; a verdict cannot.
pub fn verdict(kind: &str, item_id: &str, hidden: bool, version: u64) -> Vec<u8> {
    message(&[
        kind.as_bytes(),
        item_id.as_bytes(),
        &[hidden as u8],
        &version.to_be_bytes(),
    ])
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::identity::Identity;

    #[test]
    fn a_verdict_says_which_item_which_way_and_when() {
        let node = Identity::generate().unwrap();
        let v = verdict("post", "p1", true, 5);
        let sig = node.sign(VERDICT_LABEL, &v).unwrap();
        assert!(node.public().verify(VERDICT_LABEL, &v, &sig).is_ok());
        for other in [
            verdict("post", "p1", false, 5),
            verdict("post", "p1", true, 6),
            verdict("comment", "p1", true, 5),
        ] {
            assert!(node.public().verify(VERDICT_LABEL, &other, &sig).is_err());
        }
    }

    #[test]
    fn a_version_stamp_is_bound_to_the_item_and_its_version_and_a_deletion_is_not_a_stamp() {
        let id = Identity::generate().unwrap();
        let item = segment("s1", "Hill", "run", &[[1.0, 2.0], [1.1, 2.0]]);
        let m = version_stamp("segment", "s1", "", 7, &item);
        let sig = id.sign(VERSION_LABEL, &m).unwrap();
        assert!(id.public().verify(VERSION_LABEL, &m, &sig).is_ok());
        let other = segment("s1", "Hill 2", "run", &[[1.0, 2.0], [1.1, 2.0]]);
        for changed in [
            version_stamp("segment", "s1", "", 8, &item),
            version_stamp("segment", "s1", "", 7, &other),
            version_stamp("route", "s1", "", 7, &item),
            version_stamp("segment", "s1", "p", 7, &item),
        ] {
            assert!(id.public().verify(VERSION_LABEL, &changed, &sig).is_err());
        }
        let d = deletion("segment", "s1", "", 7);
        let dsig = id.sign(DELETE_LABEL, &d).unwrap();
        assert!(id.public().verify(DELETE_LABEL, &d, &dsig).is_ok());
        assert!(id.public().verify(VERSION_LABEL, &d, &dsig).is_err());
        assert!(id
            .public()
            .verify(DELETE_LABEL, &deletion("segment", "s1", "", 8), &dsig)
            .is_err());
    }

    #[test]
    fn owner_signatures_cover_every_field_that_sets_the_item() {
        let id = Identity::generate().unwrap();
        let line = [[48.6, 2.02], [48.61, 2.03]];
        let seg = segment("s1", "Hill", "run", &line);
        let sig = id.sign(SEGMENT_LABEL, &seg).unwrap();
        assert!(id.public().verify(SEGMENT_LABEL, &seg, &sig).is_ok());
        let moved = [[48.6, 2.02], [48.61, 2.029_999_999_999_99]];
        for changed in [
            segment("s2", "Hill", "run", &line),
            segment("s1", "Hil", "run", &line),
            segment("s1", "Hill", "ride", &line),
            segment("s1", "Hill", "run", &moved),
        ] {
            assert!(id.public().verify(SEGMENT_LABEL, &changed, &sig).is_err());
        }
        // Each kind has its own label: a segment's signature is not a route's.
        assert!(id.public().verify(ROUTE_LABEL, &seg, &sig).is_err());

        let r = public_route("r1", "Loop", "run", b"file", &line);
        let sig = id.sign(ROUTE_LABEL, &r).unwrap();
        assert!(id
            .public()
            .verify(
                ROUTE_LABEL,
                &public_route("r1", "Loop", "run", b"other", &line),
                &sig
            )
            .is_err());

        let c = challenge(
            "c1",
            "May miles",
            b"",
            0,
            "distance",
            "run",
            100_000,
            1,
            2,
            "",
        );
        let sig = id.sign(CHALLENGE_LABEL, &c).unwrap();
        for changed in [
            challenge(
                "c1",
                "May miles",
                b"",
                0,
                "distance",
                "run",
                100_001,
                1,
                2,
                "",
            ),
            challenge(
                "c1",
                "May miles",
                b"",
                0,
                "distance",
                "run",
                100_000,
                1,
                3,
                "",
            ),
            challenge(
                "c1",
                "May miles",
                b"",
                0,
                "distance",
                "run",
                100_000,
                1,
                2,
                "club",
            ),
        ] {
            assert!(id.public().verify(CHALLENGE_LABEL, &changed, &sig).is_err());
        }

        let e = event("e1", "club:x", 2, 10, 20, b"sealed");
        let sig = id.sign(EVENT_LABEL, &e).unwrap();
        assert!(id
            .public()
            .verify(
                EVENT_LABEL,
                &event("e1", "club:x", 2, 10, 21, b"sealed"),
                &sig
            )
            .is_err());
    }

    #[test]
    fn a_signed_post_checks_out_and_any_change_does_not() {
        let id = Identity::generate().unwrap();
        let m = post("p1", "activity", "followers", 2, b"sealed bytes");
        let sig = id.sign(POST_LABEL, &m).unwrap();
        let p = id.public();
        assert!(p.verify(POST_LABEL, &m, &sig).is_ok());
        for changed in [
            post("p2", "activity", "followers", 2, b"sealed bytes"),
            post("p1", "route", "followers", 2, b"sealed bytes"),
            post("p1", "activity", "public", 2, b"sealed bytes"),
            post("p1", "activity", "followers", 3, b"sealed bytes"),
            post("p1", "activity", "followers", 2, b"other bytes"),
        ] {
            assert!(p.verify(POST_LABEL, &changed, &sig).is_err());
        }
        // A post signature is not a comment signature.
        assert!(p.verify(COMMENT_LABEL, &m, &sig).is_err());
    }

    #[test]
    fn fields_cannot_shift() {
        assert_ne!(post("ab", "c", "d", 0, b""), post("a", "bc", "d", 0, b""));
        assert_ne!(
            effort("e", "s", 1, "2026-11-03"),
            effort("e", "s", 1, "2026-11-04")
        );
    }

    #[test]
    fn coordinates_come_back_from_text_to_the_last_bit() {
        // Signatures here and the stamps of map pictures hash the exact bits of a position,
        // which crosses between phone, server and database as text. Positions with few digits
        // before the point carry more after it, where a fast number reader is off by one bit
        // (found 2026-12-01 with test positions near 2 degrees east).
        for i in 0..20_000u32 {
            let step = f64::from(i) * 0.000_049_999_137;
            for v in [2.000_000_1 + step, 48.600_000_1 + step, -0.100_000_3 - step] {
                let text = serde_json::to_string(&v).unwrap();
                let back: f64 = serde_json::from_str(&text).unwrap();
                assert_eq!(back.to_bits(), v.to_bits(), "{text}");
            }
        }
    }
}
