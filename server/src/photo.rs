//! Checks a profile photo before the server keeps it. The phone already re-encodes every photo
//! (a fresh JPEG with no camera data, no location, no thumbnail, scaled down), so this is the
//! server refusing anything that did not go through that step: a photo from a modified app or a
//! hand-made request is rejected, not repaired. The server never decodes the picture itself; it
//! reads only the JPEG's segment headers.

/// What a photo is for. Each has its own size limits.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Kind {
    Avatar,
    Cover,
}

impl Kind {
    pub fn parse(s: &str) -> Option<Kind> {
        match s {
            "avatar" => Some(Kind::Avatar),
            "cover" => Some(Kind::Cover),
            _ => None,
        }
    }

    /// Most bytes a stored photo may take.
    pub fn max_bytes(self) -> usize {
        match self {
            Kind::Avatar => 96 * 1024,
            Kind::Cover => 256 * 1024,
        }
    }

    /// Largest width and height in pixels.
    fn max_edge(self) -> (u16, u16) {
        match self {
            Kind::Avatar => (512, 512),
            Kind::Cover => (1280, 640),
        }
    }
}

#[derive(Debug, PartialEq, Eq)]
pub enum PhotoError {
    TooLarge,
    NotAPlainJpeg,
    /// The file carries something other than picture data (EXIF, a comment, a thumbnail, ICC...).
    HasMetadata,
    TooManyPixels,
}

impl PhotoError {
    pub fn message(&self) -> &'static str {
        match self {
            PhotoError::TooLarge => "photo too large",
            PhotoError::NotAPlainJpeg => "photo must be a plain JPEG",
            PhotoError::HasMetadata => "photo has metadata",
            PhotoError::TooManyPixels => "photo dimensions too large",
        }
    }
}

fn be16(b: &[u8], at: usize) -> Option<usize> {
    Some(((*b.get(at)? as usize) << 8) | *b.get(at + 1)? as usize)
}

/// `Ok(())` only for a baseline or progressive JPEG made of nothing but picture segments.
pub fn check(bytes: &[u8], kind: Kind) -> Result<(), PhotoError> {
    use PhotoError::*;
    if bytes.len() > kind.max_bytes() {
        return Err(TooLarge);
    }
    if bytes.get(..2) != Some(&[0xFF, 0xD8]) {
        return Err(NotAPlainJpeg);
    }
    let mut i = 2;
    let mut frame = false;
    let mut ended = false;
    while i < bytes.len() {
        // Markers: 0xFF then a code. Repeated 0xFF is padding.
        if bytes[i] != 0xFF {
            return Err(NotAPlainJpeg);
        }
        while bytes.get(i + 1) == Some(&0xFF) {
            i += 1;
        }
        let code = *bytes.get(i + 1).ok_or(NotAPlainJpeg)?;
        i += 2;
        match code {
            0xD9 => {
                if !frame || i != bytes.len() {
                    return Err(NotAPlainJpeg);
                }
                ended = true;
                break;
            }
            // Standalone markers carry no length.
            0x01 | 0xD0..=0xD7 => continue,
            _ => {}
        }
        let len = be16(bytes, i).ok_or(NotAPlainJpeg)?;
        if len < 2 || i + len > bytes.len() {
            return Err(NotAPlainJpeg);
        }
        let seg = &bytes[i + 2..i + len];
        match code {
            // Frame header: baseline or progressive, 8-bit, grey or colour.
            0xC0 | 0xC2 => {
                if frame || seg.len() < 6 || seg[0] != 8 {
                    return Err(NotAPlainJpeg);
                }
                let h = be16(seg, 1).ok_or(NotAPlainJpeg)?;
                let w = be16(seg, 3).ok_or(NotAPlainJpeg)?;
                let comps = seg[5];
                if h == 0 || w == 0 || !(comps == 1 || comps == 3) {
                    return Err(NotAPlainJpeg);
                }
                let (mw, mh) = kind.max_edge();
                if w > mw as usize || h > mh as usize {
                    return Err(TooManyPixels);
                }
                frame = true;
            }
            // Other frame types (lossless, arithmetic, extended) are not produced by the phone.
            0xC1 | 0xC3 | 0xC5..=0xC7 | 0xC9..=0xCB | 0xCD..=0xCF => return Err(NotAPlainJpeg),
            // Tables and the scan header.
            0xC4 | 0xDB | 0xDD => {}
            0xDA => {
                if !frame {
                    return Err(NotAPlainJpeg);
                }
                // Entropy-coded data follows, up to the next real marker.
                i += len;
                while i < bytes.len() {
                    if bytes[i] == 0xFF {
                        match bytes.get(i + 1) {
                            Some(0x00) | Some(0xD0..=0xD7) => i += 2,
                            Some(_) => break,
                            None => return Err(NotAPlainJpeg),
                        }
                    } else {
                        i += 1;
                    }
                }
                continue;
            }
            // The plain JFIF header, with no embedded thumbnail, is what the phone writes.
            0xE0 => {
                let plain =
                    seg.len() == 14 && seg.starts_with(b"JFIF\0") && seg[12] == 0 && seg[13] == 0;
                if !plain {
                    return Err(HasMetadata);
                }
            }
            // Every other application segment (EXIF, XMP, ICC, maker data), comments, and
            // anything unknown.
            _ => return Err(HasMetadata),
        }
        i += len;
    }
    if ended {
        Ok(())
    } else {
        Err(NotAPlainJpeg)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A tiny valid-looking JPEG: SOI, JFIF, a table, a frame, a scan, EOI.
    fn jpeg(extra_before_frame: &[u8], w: u16, h: u16) -> Vec<u8> {
        let mut v = vec![0xFF, 0xD8];
        v.extend([0xFF, 0xE0, 0, 16]);
        v.extend(b"JFIF\0");
        v.extend([1, 1, 0, 0, 1, 0, 1, 0, 0]);
        v.extend(extra_before_frame);
        v.extend([0xFF, 0xDB, 0, 4, 0, 1]);
        v.extend([0xFF, 0xC0, 0, 11, 8]);
        v.extend(h.to_be_bytes());
        v.extend(w.to_be_bytes());
        v.extend([1, 1, 0x11, 0]);
        v.extend([0xFF, 0xDA, 0, 8, 1, 1, 0, 0, 63, 0]);
        v.extend([0x12, 0x34, 0xFF, 0x00, 0x56, 0xFF, 0xD0, 0x78]);
        v.extend([0xFF, 0xD9]);
        v
    }

    #[test]
    fn a_plain_jpeg_passes() {
        assert_eq!(check(&jpeg(&[], 400, 400), Kind::Avatar), Ok(()));
        assert_eq!(check(&jpeg(&[], 1080, 360), Kind::Cover), Ok(()));
    }

    #[test]
    fn exif_xmp_icc_and_comments_are_refused() {
        for code in [0xE1u8, 0xE2, 0xED, 0xEE, 0xFE] {
            let seg = [0xFF, code, 0, 6, b'x', b'x', b'x', b'x'];
            assert_eq!(
                check(&jpeg(&seg, 400, 400), Kind::Avatar),
                Err(PhotoError::HasMetadata),
                "segment {code:#x}"
            );
        }
    }

    #[test]
    fn a_jfif_header_with_a_thumbnail_is_refused() {
        let mut t = jpeg(&[], 400, 400);
        let at = 2 + 4 + 5 + 7; // the two thumbnail size bytes of the JFIF header
        t[at] = 1;
        t[at + 1] = 1;
        assert_eq!(check(&t, Kind::Avatar), Err(PhotoError::HasMetadata));
    }

    #[test]
    fn size_and_dimension_limits_hold() {
        assert_eq!(
            check(&jpeg(&[], 513, 100), Kind::Avatar),
            Err(PhotoError::TooManyPixels)
        );
        assert_eq!(
            check(&jpeg(&[], 100, 513), Kind::Avatar),
            Err(PhotoError::TooManyPixels)
        );
        assert_eq!(
            check(&jpeg(&[], 1281, 100), Kind::Cover),
            Err(PhotoError::TooManyPixels)
        );
        let mut big = jpeg(&[], 400, 400);
        big.splice(2..2, std::iter::repeat_n(0u8, 97 * 1024));
        assert_eq!(check(&big, Kind::Avatar), Err(PhotoError::TooLarge));
    }

    #[test]
    fn other_files_and_broken_jpegs_are_refused() {
        assert_eq!(check(b"", Kind::Avatar), Err(PhotoError::NotAPlainJpeg));
        assert_eq!(
            check(b"GIF89a....", Kind::Avatar),
            Err(PhotoError::NotAPlainJpeg)
        );
        assert_eq!(
            check(&[0x89, b'P', b'N', b'G'], Kind::Avatar),
            Err(PhotoError::NotAPlainJpeg)
        );
        let ok = jpeg(&[], 400, 400);
        // cut off before the end
        assert_eq!(
            check(&ok[..ok.len() - 2], Kind::Avatar),
            Err(PhotoError::NotAPlainJpeg)
        );
        // bytes after the end
        let mut tail = ok.clone();
        tail.extend([0xFF, 0xE1, 0, 2]);
        assert_eq!(check(&tail, Kind::Avatar), Err(PhotoError::NotAPlainJpeg));
        // a segment that claims to run past the file
        let mut long = ok.clone();
        long[4] = 0xFF;
        assert!(check(&long, Kind::Avatar).is_err());
        // a scan with no frame
        let mut v = vec![
            0xFF, 0xD8, 0xFF, 0xDA, 0, 8, 1, 1, 0, 0, 63, 0, 1, 2, 0xFF, 0xD9,
        ];
        assert_eq!(check(&v, Kind::Avatar), Err(PhotoError::NotAPlainJpeg));
        v.truncate(3);
        assert!(check(&v, Kind::Avatar).is_err());
    }

    /// Frame size (width, height) from the first frame header.
    fn frame_size(b: &[u8]) -> (usize, usize) {
        let at = b
            .windows(2)
            .position(|w| w == [0xFF, 0xC0] || w == [0xFF, 0xC2])
            .expect("a frame");
        (be16(b, at + 7).unwrap(), be16(b, at + 5).unwrap())
    }

    fn contains(hay: &[u8], needle: &[u8]) -> bool {
        hay.windows(needle.len()).any(|w| w == needle)
    }

    /// Runs on files made by the phone's own recode (debug build, `PhotoCheck`). Set
    /// WAYPOINT_PHOTO_SAMPLES to the folder pulled from the phone.
    #[test]
    #[ignore = "needs the folder of test pictures pulled from a phone"]
    fn what_the_phone_makes_passes_and_carries_nothing_extra() {
        let dir = std::env::var("WAYPOINT_PHOTO_SAMPLES").expect("WAYPOINT_PHOTO_SAMPLES");
        let mut seen = 0;
        for case in ["landscape", "portrait_rotated", "small", "wide_gamut"] {
            let input = std::fs::read(format!("{dir}/{case}_in.jpg")).expect("input");
            assert!(
                contains(&input, b"Exif"),
                "{case}: the test picture really carries camera data"
            );
            assert!(contains(&input, b"TestMaker"), "{case}: and the make");
            for (name, kind) in [("avatar", Kind::Avatar), ("cover", Kind::Cover)] {
                let out = std::fs::read(format!("{dir}/{case}_{name}.jpg")).expect("output");
                assert_eq!(check(&out, kind), Ok(()), "{case} {name}");
                for needle in [
                    &b"Exif"[..],
                    b"TestMaker",
                    b"TestModel",
                    b"ICC_PROFILE",
                    b"http://ns.adobe",
                    b"2026:11:03",
                ] {
                    assert!(
                        !contains(&out, needle),
                        "{case} {name} still holds {:?}",
                        String::from_utf8_lossy(needle)
                    );
                }
                let (w, h) = frame_size(&out);
                match (case, name) {
                    ("small", "avatar") => {
                        assert_eq!((w, h), (200, 200), "cut square, not enlarged")
                    }
                    ("small", "cover") => assert_eq!((w, h), (300, 100), "cut 3:1, not enlarged"),
                    (_, "avatar") => assert_eq!((w, h), (384, 384)),
                    (_, "cover") => assert_eq!((w, h), (1080, 360)),
                    _ => unreachable!(),
                }
                println!(
                    "{case} {name}: {} bytes, {w}x{h}, input {} bytes",
                    out.len(),
                    input.len()
                );
                seen += 1;
            }
        }
        assert_eq!(seen, 8);
    }

    #[test]
    fn arithmetic_and_lossless_frames_are_refused() {
        for code in [0xC1u8, 0xC3, 0xC9, 0xCF] {
            let mut v = jpeg(&[], 400, 400);
            let at = v.iter().position(|&b| b == 0xC0).unwrap();
            v[at] = code;
            assert_eq!(
                check(&v, Kind::Avatar),
                Err(PhotoError::NotAPlainJpeg),
                "{code:#x}"
            );
        }
    }
}
