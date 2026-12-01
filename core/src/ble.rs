//! Bluetooth LE heart-rate strap data, as defined by the Bluetooth SIG Heart Rate Service
//! (characteristic 0x2A37, "Heart Rate Measurement"). Parsing lives here so that Android and,
//! later, iOS share one tested implementation.

/// Lowest and highest heart rates accepted as real. Anything else is a sensor glitch.
pub const MIN_BPM: u16 = 25;
pub const MAX_BPM: u16 = 250;

#[derive(Debug, Clone, PartialEq)]
pub struct HeartRateSample {
    pub bpm: u16,
    /// Whether the strap reports skin contact: `Some(false)` means it is not touching the skin
    /// and the value should not be trusted. `None` if the strap does not report contact.
    pub contact: Option<bool>,
    /// Beat-to-beat intervals in milliseconds, when the strap sends them.
    pub rr_ms: Vec<f64>,
}

impl HeartRateSample {
    /// True when the value can be recorded: in a sensible range and not flagged as off-skin.
    pub fn is_usable(&self) -> bool {
        (MIN_BPM..=MAX_BPM).contains(&self.bpm) && self.contact != Some(false)
    }
}

/// Parses one Heart Rate Measurement notification. Returns `None` for malformed data.
///
/// Layout: a flags byte, then the heart rate (one byte, or two when bit 0 is set), then optional
/// energy expended (two bytes, bit 3) and RR intervals in 1/1024 s (two bytes each, bit 4).
/// Bits 1 and 2 give the sensor contact status: bit 2 says contact is supported, bit 1 whether
/// it is detected.
pub fn parse_heart_rate(data: &[u8]) -> Option<HeartRateSample> {
    let flags = *data.first()?;
    let mut i = 1usize;
    let bpm = if flags & 0x01 != 0 {
        let v = u16::from_le_bytes([*data.get(i)?, *data.get(i + 1)?]);
        i += 2;
        v
    } else {
        let v = u16::from(*data.get(i)?);
        i += 1;
        v
    };
    let contact = if flags & 0x04 != 0 {
        Some(flags & 0x02 != 0)
    } else {
        None
    };
    if flags & 0x08 != 0 {
        data.get(i + 1)?; // energy expended: present but not used
        i += 2;
    }
    let mut rr_ms = Vec::new();
    if flags & 0x10 != 0 {
        while i + 1 < data.len() {
            let raw = u16::from_le_bytes([data[i], data[i + 1]]);
            rr_ms.push(f64::from(raw) * 1000.0 / 1024.0);
            i += 2;
        }
    }
    Some(HeartRateSample {
        bpm,
        contact,
        rr_ms,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn eight_bit_value() {
        let s = parse_heart_rate(&[0x00, 72]).unwrap();
        assert_eq!(s.bpm, 72);
        assert_eq!(s.contact, None);
        assert!(s.rr_ms.is_empty());
        assert!(s.is_usable());
    }

    #[test]
    fn sixteen_bit_value() {
        let s = parse_heart_rate(&[0x01, 0xB4, 0x00]).unwrap(); // 180 as u16 little-endian
        assert_eq!(s.bpm, 180);
        let big = parse_heart_rate(&[0x01, 0x2C, 0x01]).unwrap(); // 300: impossible
        assert_eq!(big.bpm, 300);
        assert!(!big.is_usable());
    }

    #[test]
    fn contact_status() {
        // bit 2 set (supported), bit 1 clear: not touching the skin.
        let off = parse_heart_rate(&[0x04, 90]).unwrap();
        assert_eq!(off.contact, Some(false));
        assert!(!off.is_usable(), "off-skin readings are not recorded");
        // bits 2 and 1 set: contact detected.
        let on = parse_heart_rate(&[0x06, 90]).unwrap();
        assert_eq!(on.contact, Some(true));
        assert!(on.is_usable());
        // bit 1 alone without bit 2 means "not supported": contact unknown, not "off".
        assert_eq!(parse_heart_rate(&[0x02, 90]).unwrap().contact, None);
    }

    #[test]
    fn rr_intervals_are_converted_from_1024ths_of_a_second() {
        // flags: 8-bit hr + RR present. Two RR values: 1024 (1000 ms) and 512 (500 ms).
        let s = parse_heart_rate(&[0x10, 60, 0x00, 0x04, 0x00, 0x02]).unwrap();
        assert_eq!(s.bpm, 60);
        assert_eq!(s.rr_ms, vec![1000.0, 500.0]);
    }

    #[test]
    fn energy_expended_is_skipped_correctly() {
        // flags: energy (0x08) + RR (0x10), 8-bit hr, energy 0x1234, one RR of 1024.
        let s = parse_heart_rate(&[0x18, 75, 0x34, 0x12, 0x00, 0x04]).unwrap();
        assert_eq!(s.bpm, 75);
        assert_eq!(s.rr_ms, vec![1000.0]);
    }

    #[test]
    fn a_trailing_odd_byte_is_ignored_not_a_crash() {
        let s = parse_heart_rate(&[0x10, 60, 0x00, 0x04, 0xFF]).unwrap();
        assert_eq!(s.rr_ms, vec![1000.0]);
    }

    #[test]
    fn malformed_data_is_refused() {
        assert_eq!(parse_heart_rate(&[]), None);
        assert_eq!(parse_heart_rate(&[0x00]), None, "flags but no value");
        assert_eq!(
            parse_heart_rate(&[0x01, 0x50]),
            None,
            "16-bit value cut short"
        );
        assert_eq!(
            parse_heart_rate(&[0x08, 70, 0x01]),
            None,
            "energy field cut short"
        );
    }

    #[test]
    fn the_usable_range_is_exact() {
        let mk = |bpm| HeartRateSample {
            bpm,
            contact: None,
            rr_ms: vec![],
        };
        assert!(!mk(24).is_usable());
        assert!(mk(25).is_usable());
        assert!(mk(250).is_usable());
        assert!(!mk(251).is_usable());
        assert!(!mk(0).is_usable());
    }

    #[test]
    fn random_bytes_never_panic() {
        let mut x: u64 = 0x1234_5678_9ABC_DEF0;
        for _ in 0..5000 {
            x ^= x << 13;
            x ^= x >> 7;
            x ^= x << 17;
            let n = (x % 12) as usize;
            let bytes: Vec<u8> = (0..n).map(|i| (x >> (i * 5)) as u8).collect();
            let _ = parse_heart_rate(&bytes);
        }
    }
}
