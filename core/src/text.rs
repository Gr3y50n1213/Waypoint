//! **Text cleaning** shared by the phone and the server: a name or title is cleaned on the phone
//! *before* it is signed, with the same rule the server applies before keeping it, so the kept
//! text is exactly the signed text (server `routes::kept_as_signed`).

/// The longest name or title kept for routes, segments and challenges.
pub const MAX_NAME: usize = 80;

/// Single line, no control characters, at most `max` characters.
pub fn clean_text(raw: &str, max: usize) -> String {
    let s: String = raw
        .chars()
        .map(|c| if c == '\n' || c == '\t' { ' ' } else { c })
        .collect();
    let s: String = s
        .chars()
        .filter(|c| !c.is_control() && !invisible(*c))
        .collect();
    s.trim().chars().take(max).collect()
}

/// Characters that draw nothing, break a line or flip the text direction, which could make one
/// name pass for another or a one-line field show as two: zero-width spaces and joiners, soft
/// hyphens, combining and variation selectors, direction marks and overrides, line and paragraph
/// separators, Hangul fillers, tag characters and the byte order mark.
pub fn invisible(c: char) -> bool {
    matches!(
        u32::from(c),
        0x00AD
            | 0x034F
            | 0x061C
            | 0x115F..=0x1160
            | 0x17B4..=0x17B5
            | 0x180B..=0x180F
            | 0x200B..=0x200F
            | 0x2028..=0x202E
            | 0x2060..=0x206F
            | 0x3164
            | 0xFE00..=0xFE0F
            | 0xFEFF
            | 0xFFA0
            | 0xFFF9..=0xFFFB
            | 0x1D173..=0x1D17A
            | 0xE0000..=0xE007F
            | 0xE0100..=0xE01EF
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cleaning_twice_changes_nothing() {
        let long = "x".repeat(200);
        for raw in [
            "  Hill loop \u{26F0}\u{FE0F}  ",
            "a\tb\nc",
            "\u{1F3C3}\u{200D}\u{2640}\u{FE0F} run",
            long.as_str(),
        ] {
            let once = clean_text(raw, MAX_NAME);
            assert_eq!(clean_text(&once, MAX_NAME), once);
            assert!(once.chars().count() <= MAX_NAME);
        }
        assert_eq!(
            clean_text("  Hill loop \u{26F0}\u{FE0F}  ", MAX_NAME),
            "Hill loop \u{26F0}"
        );
    }
}
