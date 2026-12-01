//! Bluetooth sensors beyond heart rate, as the Bluetooth SIG defines them, so any brand works with
//! no maker's approval: running speed and cadence (footpods, 0x2A53), cycling speed and cadence
//! (0x2A5B), cycling power (0x2A63), and fitness machines (FTMS: treadmills 0x2ACD, indoor bikes
//! 0x2AD2). Field order, sizes and scales are from the SIG's GATT Specification Supplement
//! (bitbucket.org/bluetooth-SIG/public, gss/, read 2026-11-07). Parsing lives here so Android
//! and, later, iOS share one tested implementation (as ble.rs does for heart rate).
//!
//! Every parser returns None for data too short for what its flags announce, rather than guess.

/// Reads little-endian fields in order, failing when the data runs out.
struct Reader<'a> {
    data: &'a [u8],
    at: usize,
}

impl<'a> Reader<'a> {
    fn new(data: &'a [u8]) -> Self {
        Reader { data, at: 0 }
    }
    fn take(&mut self, n: usize) -> Option<&'a [u8]> {
        let s = self.data.get(self.at..self.at + n)?;
        self.at += n;
        Some(s)
    }
    fn u8(&mut self) -> Option<u8> {
        self.take(1).map(|b| b[0])
    }
    fn u16(&mut self) -> Option<u16> {
        self.take(2).map(|b| u16::from_le_bytes([b[0], b[1]]))
    }
    fn i16(&mut self) -> Option<i16> {
        self.take(2).map(|b| i16::from_le_bytes([b[0], b[1]]))
    }
    fn u24(&mut self) -> Option<u32> {
        self.take(3)
            .map(|b| u32::from_le_bytes([b[0], b[1], b[2], 0]))
    }
    fn u32(&mut self) -> Option<u32> {
        self.take(4)
            .map(|b| u32::from_le_bytes([b[0], b[1], b[2], b[3]]))
    }
}

fn bit(flags: u16, n: u16) -> bool {
    flags & (1 << n) != 0
}

/// What a treadmill reports (FTMS Treadmill Data).
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Treadmill {
    pub speed_ms: Option<f64>,
    /// Since the session on the treadmill began.
    pub distance_m: Option<f64>,
    pub incline_pct: Option<f64>,
    pub elevation_gain_m: Option<f64>,
    pub heart_bpm: Option<u16>,
    pub elapsed_s: Option<u16>,
    pub power_w: Option<i16>,
}

/// Parses one Treadmill Data notification (0x2ACD).
pub fn parse_treadmill(data: &[u8]) -> Option<Treadmill> {
    let mut r = Reader::new(data);
    let f = r.u16()?;
    let mut out = Treadmill::default();
    // Bit 0 is "More Data": the speed is there when it is NOT set.
    if !bit(f, 0) {
        out.speed_ms = Some(f64::from(r.u16()?) / 100.0 / 3.6);
    }
    if bit(f, 1) {
        r.u16()?; // average speed
    }
    if bit(f, 2) {
        out.distance_m = Some(f64::from(r.u24()?));
    }
    if bit(f, 3) {
        out.incline_pct = Some(f64::from(r.i16()?) / 10.0);
        r.i16()?; // ramp angle
    }
    if bit(f, 4) {
        out.elevation_gain_m = Some(f64::from(r.u16()?) / 10.0);
        r.u16()?; // negative elevation gain
    }
    if bit(f, 5) {
        r.u16()?; // instantaneous pace, s per 500 m
    }
    if bit(f, 6) {
        r.u16()?; // average pace
    }
    if bit(f, 7) {
        r.take(5)?; // energy: total, per hour, per minute
    }
    if bit(f, 8) {
        out.heart_bpm = Some(u16::from(r.u8()?)).filter(|b| *b > 0);
    }
    if bit(f, 9) {
        r.u8()?; // metabolic equivalent
    }
    if bit(f, 10) {
        out.elapsed_s = Some(r.u16()?);
    }
    if bit(f, 11) {
        r.u16()?; // remaining time
    }
    if bit(f, 12) {
        r.i16()?; // force on belt
        out.power_w = Some(r.i16()?);
    }
    Some(out)
}

/// What a rowing machine reports (FTMS Rower Data). Distance, pace and power are the
/// machine's own: a rowing machine's distance is never worked out from anything else.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Rower {
    /// Strokes a minute.
    pub stroke_rate: Option<f64>,
    pub stroke_count: Option<u16>,
    pub distance_m: Option<f64>,
    /// From the machine's pace (seconds per 500 m).
    pub speed_ms: Option<f64>,
    pub power_w: Option<i16>,
    pub heart_bpm: Option<u16>,
    pub elapsed_s: Option<u16>,
}

/// Parses one Rower Data notification (0x2AD1).
pub fn parse_rower(data: &[u8]) -> Option<Rower> {
    let mut r = Reader::new(data);
    let f = r.u16()?;
    let mut out = Rower::default();
    // Bit 0 is "More Data": stroke rate and count are there when it is NOT set.
    if !bit(f, 0) {
        out.stroke_rate = Some(f64::from(r.u8()?) / 2.0);
        out.stroke_count = Some(r.u16()?);
    }
    if bit(f, 1) {
        r.u8()?; // average stroke rate
    }
    if bit(f, 2) {
        out.distance_m = Some(f64::from(r.u24()?));
    }
    if bit(f, 3) {
        let pace = r.u16()?; // seconds per 500 m
        out.speed_ms = (pace > 0 && pace < 0xFFFF).then(|| 500.0 / f64::from(pace));
    }
    if bit(f, 4) {
        r.u16()?; // average pace
    }
    if bit(f, 5) {
        out.power_w = Some(r.i16()?);
    }
    if bit(f, 6) {
        r.i16()?; // average power
    }
    if bit(f, 7) {
        r.i16()?; // resistance level
    }
    if bit(f, 8) {
        r.take(5)?; // energy: total, per hour, per minute
    }
    if bit(f, 9) {
        out.heart_bpm = Some(u16::from(r.u8()?)).filter(|b| *b > 0);
    }
    if bit(f, 10) {
        r.u8()?; // metabolic equivalent
    }
    if bit(f, 11) {
        out.elapsed_s = Some(r.u16()?);
    }
    Some(out)
}

/// What a cross trainer (elliptical) reports (FTMS Cross Trainer Data).
#[derive(Debug, Clone, Default, PartialEq)]
pub struct CrossTrainer {
    pub speed_ms: Option<f64>,
    pub distance_m: Option<f64>,
    pub steps_per_min: Option<u16>,
    pub power_w: Option<i16>,
    pub heart_bpm: Option<u16>,
    pub elapsed_s: Option<u16>,
}

/// Parses one Cross Trainer Data notification (0x2ACE). Its flags take three bytes.
pub fn parse_cross_trainer(data: &[u8]) -> Option<CrossTrainer> {
    let mut r = Reader::new(data);
    let f = r.u24()?;
    let b = |n: u32| f & (1 << n) != 0;
    let mut out = CrossTrainer::default();
    if !b(0) {
        out.speed_ms = Some(f64::from(r.u16()?) / 100.0 / 3.6);
    }
    if b(1) {
        r.u16()?; // average speed
    }
    if b(2) {
        out.distance_m = Some(f64::from(r.u24()?));
    }
    if b(3) {
        out.steps_per_min = Some(r.u16()?);
        r.u16()?; // average step rate
    }
    if b(4) {
        r.u16()?; // stride count
    }
    if b(5) {
        r.u16()?; // positive elevation gain
        r.u16()?; // negative elevation gain
    }
    if b(6) {
        r.i16()?; // inclination
        r.i16()?; // ramp angle
    }
    if b(7) {
        r.i16()?; // resistance level
    }
    if b(8) {
        out.power_w = Some(r.i16()?);
    }
    if b(9) {
        r.i16()?; // average power
    }
    if b(10) {
        r.take(5)?; // energy
    }
    if b(11) {
        out.heart_bpm = Some(u16::from(r.u8()?)).filter(|x| *x > 0);
    }
    if b(12) {
        r.u8()?; // metabolic equivalent
    }
    if b(13) {
        out.elapsed_s = Some(r.u16()?);
    }
    Some(out)
}

/// What a stair climber reports (FTMS Stair Climber Data). No distance: a stair climber has
/// none to give.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct StairClimber {
    pub floors: Option<u16>,
    pub steps_per_min: Option<u16>,
    pub elevation_gain_m: Option<f64>,
    pub heart_bpm: Option<u16>,
    pub elapsed_s: Option<u16>,
}

/// Parses one Stair Climber Data notification (0x2AD0).
pub fn parse_stair_climber(data: &[u8]) -> Option<StairClimber> {
    let mut r = Reader::new(data);
    let f = r.u16()?;
    let mut out = StairClimber::default();
    if !bit(f, 0) {
        out.floors = Some(r.u16()?);
    }
    if bit(f, 1) {
        out.steps_per_min = Some(r.u16()?);
    }
    if bit(f, 2) {
        r.u16()?; // average step rate
    }
    if bit(f, 3) {
        out.elevation_gain_m = Some(f64::from(r.u16()?));
    }
    if bit(f, 4) {
        r.u16()?; // stride count
    }
    if bit(f, 5) {
        r.take(5)?; // energy
    }
    if bit(f, 6) {
        out.heart_bpm = Some(u16::from(r.u8()?)).filter(|x| *x > 0);
    }
    if bit(f, 7) {
        r.u8()?; // metabolic equivalent
    }
    if bit(f, 8) {
        out.elapsed_s = Some(r.u16()?);
    }
    Some(out)
}

/// What an indoor bike or smart trainer reports (FTMS Indoor Bike Data).
#[derive(Debug, Clone, Default, PartialEq)]
pub struct IndoorBike {
    pub speed_ms: Option<f64>,
    pub cadence_rpm: Option<f64>,
    pub distance_m: Option<f64>,
    pub power_w: Option<i16>,
    pub heart_bpm: Option<u16>,
    pub elapsed_s: Option<u16>,
}

/// Parses one Indoor Bike Data notification (0x2AD2).
pub fn parse_indoor_bike(data: &[u8]) -> Option<IndoorBike> {
    let mut r = Reader::new(data);
    let f = r.u16()?;
    let mut out = IndoorBike::default();
    if !bit(f, 0) {
        out.speed_ms = Some(f64::from(r.u16()?) / 100.0 / 3.6);
    }
    if bit(f, 1) {
        r.u16()?; // average speed
    }
    if bit(f, 2) {
        out.cadence_rpm = Some(f64::from(r.u16()?) / 2.0);
    }
    if bit(f, 3) {
        r.u16()?; // average cadence
    }
    if bit(f, 4) {
        out.distance_m = Some(f64::from(r.u24()?));
    }
    if bit(f, 5) {
        r.u8()?; // resistance level (one byte in the current specification)
    }
    if bit(f, 6) {
        out.power_w = Some(r.i16()?);
    }
    if bit(f, 7) {
        r.i16()?; // average power
    }
    if bit(f, 8) {
        r.take(5)?; // energy
    }
    if bit(f, 9) {
        out.heart_bpm = Some(u16::from(r.u8()?)).filter(|b| *b > 0);
    }
    if bit(f, 10) {
        r.u8()?; // metabolic equivalent
    }
    if bit(f, 11) {
        out.elapsed_s = Some(r.u16()?);
    }
    Some(out)
}

/// What a running footpod reports (Running Speed and Cadence Measurement).
#[derive(Debug, Clone, PartialEq)]
pub struct Footpod {
    pub speed_ms: f64,
    /// Steps per minute.
    pub cadence_spm: u8,
    pub stride_m: Option<f64>,
    pub distance_m: Option<f64>,
    /// Some(true) running, Some(false) walking, None when the pod does not say.
    pub running: Option<bool>,
}

/// Parses one RSC Measurement notification (0x2A53).
pub fn parse_footpod(data: &[u8]) -> Option<Footpod> {
    let mut r = Reader::new(data);
    let f = u16::from(r.u8()?);
    let speed_ms = f64::from(r.u16()?) / 256.0;
    let cadence_spm = r.u8()?;
    let stride_m = if bit(f, 0) {
        Some(f64::from(r.u16()?) / 100.0)
    } else {
        None
    };
    let distance_m = if bit(f, 1) {
        Some(f64::from(r.u32()?) / 10.0)
    } else {
        None
    };
    Some(Footpod {
        speed_ms,
        cadence_spm,
        stride_m,
        distance_m,
        running: Some(bit(f, 2)),
    })
}

/// Cumulative revolution counts and their event times, as cadence and speed sensors and power
/// meters send them. Rates come from two of these in a row ([RevRate]).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Revolutions {
    pub count: u32,
    /// Event time in sensor ticks (see [RevRate::new]); wraps around at 65536.
    pub time: u16,
}

/// What a cycling speed and cadence sensor reports (CSC Measurement, 0x2A5B).
#[derive(Debug, Clone, Default, PartialEq)]
pub struct CadenceSpeed {
    /// Wheel revolutions and time in 1/1024 s.
    pub wheel: Option<Revolutions>,
    /// Crank revolutions (16-bit, wraps) and time in 1/1024 s.
    pub crank: Option<Revolutions>,
}

/// Parses one CSC Measurement notification (0x2A5B).
pub fn parse_cadence_speed(data: &[u8]) -> Option<CadenceSpeed> {
    let mut r = Reader::new(data);
    let f = u16::from(r.u8()?);
    let mut out = CadenceSpeed::default();
    if bit(f, 0) {
        out.wheel = Some(Revolutions {
            count: r.u32()?,
            time: r.u16()?,
        });
    }
    if bit(f, 1) {
        out.crank = Some(Revolutions {
            count: u32::from(r.u16()?),
            time: r.u16()?,
        });
    }
    Some(out)
}

/// What a power meter reports (Cycling Power Measurement, 0x2A63).
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Power {
    pub power_w: i16,
    /// Share from the right pedal, in percent, when the meter knows.
    pub balance_pct: Option<f64>,
    /// Wheel revolutions and time in 1/2048 s.
    pub wheel: Option<Revolutions>,
    /// Crank revolutions (16-bit) and time in 1/1024 s.
    pub crank: Option<Revolutions>,
}

/// Parses one Cycling Power Measurement notification (0x2A63).
pub fn parse_power(data: &[u8]) -> Option<Power> {
    let mut r = Reader::new(data);
    let f = r.u16()?;
    let mut out = Power {
        power_w: r.i16()?,
        ..Default::default()
    };
    if bit(f, 0) {
        out.balance_pct = Some(f64::from(r.u8()?) / 2.0);
    }
    if bit(f, 2) {
        r.u16()?; // accumulated torque
    }
    if bit(f, 4) {
        out.wheel = Some(Revolutions {
            count: r.u32()?,
            time: r.u16()?,
        });
    }
    if bit(f, 5) {
        out.crank = Some(Revolutions {
            count: u32::from(r.u16()?),
            time: r.u16()?,
        });
    }
    Some(out)
}

/// Turns successive cumulative revolutions into revolutions per second. Handles the counters
/// wrapping around, and a sensor that keeps sending the same reading because nothing turns: after
/// [RevRate::STILL_AFTER] unchanged readings the rate is 0.
#[derive(Debug, Clone)]
pub struct RevRate {
    ticks_per_s: f64,
    /// Where a revolution count wraps: 65536 for 16-bit crank counts, 2^32 for wheels.
    count_wrap: u64,
    last: Option<Revolutions>,
    unchanged: u32,
}

impl RevRate {
    /// Readings in a row with no new revolution before the rate counts as 0 (sensors send about
    /// one a second).
    pub const STILL_AFTER: u32 = 3;

    /// [ticks_per_s]: 1024 for cadence sensors and crank data, 2048 for a power meter's wheel.
    pub fn new(ticks_per_s: f64, count_bits: u32) -> Self {
        RevRate {
            ticks_per_s,
            count_wrap: 1u64 << count_bits,
            last: None,
            unchanged: 0,
        }
    }

    /// A counter carrying on from a reading kept elsewhere (the phone keeps it between messages).
    pub fn resume(
        ticks_per_s: f64,
        count_bits: u32,
        last: Option<Revolutions>,
        unchanged: u32,
    ) -> Self {
        RevRate {
            last,
            unchanged,
            ..Self::new(ticks_per_s, count_bits)
        }
    }

    /// What to keep for [RevRate::resume]: the last reading and how many in a row were the same.
    pub fn state(&self) -> (Option<Revolutions>, u32) {
        (self.last, self.unchanged)
    }

    /// The rate since the previous reading, or None until there is one to compare with (or while
    /// the sensor repeats itself, before it counts as stopped).
    pub fn push(&mut self, now: Revolutions) -> Option<f64> {
        let prev = self.last.replace(now)?;
        let dt_ticks = u64::from(now.time.wrapping_sub(prev.time));
        let d_revs =
            (u64::from(now.count) + self.count_wrap - u64::from(prev.count)) % self.count_wrap;
        if dt_ticks == 0 || d_revs == 0 {
            self.unchanged += 1;
            return (self.unchanged >= Self::STILL_AFTER).then_some(0.0);
        }
        self.unchanged = 0;
        let rate = d_revs as f64 / (dt_ticks as f64 / self.ticks_per_s);
        // More than 3,000 revolutions a minute is not a person; it is a glitch.
        (rate <= 50.0).then_some(rate)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rower_data_reads_stroke_rate_distance_pace_power_and_heart_rate() {
        // Flags: bit 2 distance, 3 pace, 5 power, 9 heart rate, 11 elapsed; bit 0 clear, so
        // stroke rate and count come first.
        let flags: u16 = (1 << 2) | (1 << 3) | (1 << 5) | (1 << 9) | (1 << 11);
        let mut d = flags.to_le_bytes().to_vec();
        d.push(56); // 28 strokes a minute (0.5 units)
        d.extend_from_slice(&120u16.to_le_bytes()); // stroke count
        d.extend_from_slice(&[0xE8, 0x03, 0x00]); // 1000 m
        d.extend_from_slice(&125u16.to_le_bytes()); // 2:05 per 500 m
        d.extend_from_slice(&180i16.to_le_bytes()); // 180 W
        d.push(152); // heart rate
        d.extend_from_slice(&300u16.to_le_bytes()); // 5:00
        let r = parse_rower(&d).unwrap();
        assert_eq!(r.stroke_rate, Some(28.0));
        assert_eq!(r.stroke_count, Some(120));
        assert_eq!(r.distance_m, Some(1000.0));
        assert!((r.speed_ms.unwrap() - 4.0).abs() < 1e-9);
        assert_eq!(r.power_w, Some(180));
        assert_eq!(r.heart_bpm, Some(152));
        assert_eq!(r.elapsed_s, Some(300));
        // "More data" set: no stroke fields; a cut-off message is refused, never misread.
        let more: u16 = 1 | (1 << 2);
        let mut m = more.to_le_bytes().to_vec();
        m.extend_from_slice(&[0x10, 0x00, 0x00]);
        assert_eq!(parse_rower(&m).unwrap().distance_m, Some(16.0));
        assert!(parse_rower(&d[..6]).is_none());
    }

    #[test]
    fn cross_trainer_data_has_three_flag_bytes() {
        // Bits 2 distance, 3 steps, 8 power, 11 heart rate; speed present (bit 0 clear).
        let flags: u32 = (1 << 2) | (1 << 3) | (1 << 8) | (1 << 11);
        let mut d = flags.to_le_bytes()[..3].to_vec();
        d.extend_from_slice(&900u16.to_le_bytes()); // 9.00 km/h
        d.extend_from_slice(&[0x2C, 0x01, 0x00]); // 300 m
        d.extend_from_slice(&140u16.to_le_bytes()); // steps a minute
        d.extend_from_slice(&138u16.to_le_bytes()); // average
        d.extend_from_slice(&150i16.to_le_bytes()); // power
        d.push(140);
        let c = parse_cross_trainer(&d).unwrap();
        assert!((c.speed_ms.unwrap() - 2.5).abs() < 1e-9);
        assert_eq!(c.distance_m, Some(300.0));
        assert_eq!(c.steps_per_min, Some(140));
        assert_eq!(c.power_w, Some(150));
        assert_eq!(c.heart_bpm, Some(140));
        assert!(parse_cross_trainer(&d[..2]).is_none());
    }

    #[test]
    fn stair_climber_data_gives_floors_and_climb_never_distance() {
        let flags: u16 = (1 << 1) | (1 << 3) | (1 << 6);
        let mut d = flags.to_le_bytes().to_vec();
        d.extend_from_slice(&42u16.to_le_bytes()); // floors
        d.extend_from_slice(&80u16.to_le_bytes()); // steps a minute
        d.extend_from_slice(&126u16.to_le_bytes()); // metres climbed
        d.push(0); // no heart rate (0 means none)
        let s = parse_stair_climber(&d).unwrap();
        assert_eq!(s.floors, Some(42));
        assert_eq!(s.steps_per_min, Some(80));
        assert_eq!(s.elevation_gain_m, Some(126.0));
        assert_eq!(s.heart_bpm, None);
    }

    #[test]
    fn a_treadmill_with_speed_distance_incline_and_heart_rate() {
        // Flags: bits 2 (distance), 3 (incline + ramp), 8 (heart rate), 10 (elapsed); bit 0 clear,
        // so the speed comes first.
        let flags: u16 = (1 << 2) | (1 << 3) | (1 << 8) | (1 << 10);
        let mut d = flags.to_le_bytes().to_vec();
        d.extend(1080u16.to_le_bytes()); // 10.80 km/h
        d.extend([0xB8, 0x0B, 0x00]); // 3000 m
        d.extend(15i16.to_le_bytes()); // 1.5 %
        d.extend(9i16.to_le_bytes()); // ramp 0.9 degrees
        d.push(152); // bpm
        d.extend(1200u16.to_le_bytes()); // 20 minutes
        let t = parse_treadmill(&d).unwrap();
        assert!((t.speed_ms.unwrap() - 3.0).abs() < 1e-9);
        assert_eq!(t.distance_m, Some(3000.0));
        assert_eq!(t.incline_pct, Some(1.5));
        assert_eq!(t.heart_bpm, Some(152));
        assert_eq!(t.elapsed_s, Some(1200));
        assert_eq!(t.power_w, None);
    }

    #[test]
    fn treadmill_pace_is_two_bytes_so_what_follows_lines_up() {
        // Pace (bit 5) and average pace (bit 6) are uint16 in the current specification; heart
        // rate after them must still be read right.
        let flags: u16 = 1 | (1 << 5) | (1 << 6) | (1 << 8);
        let mut d = flags.to_le_bytes().to_vec();
        d.extend(150u16.to_le_bytes()); // 2:30 per 500 m
        d.extend(155u16.to_le_bytes());
        d.push(140);
        let t = parse_treadmill(&d).unwrap();
        assert_eq!(t.speed_ms, None, "bit 0 set: no speed in this notification");
        assert_eq!(t.heart_bpm, Some(140));
    }

    #[test]
    fn a_treadmill_notification_cut_short_is_refused() {
        let flags: u16 = 1 << 2;
        let mut d = flags.to_le_bytes().to_vec();
        d.extend(1000u16.to_le_bytes());
        d.extend([0x10, 0x00]); // distance needs three bytes
        assert_eq!(parse_treadmill(&d), None);
        assert_eq!(parse_treadmill(&[0x00]), None);
    }

    #[test]
    fn an_indoor_bike_with_cadence_power_and_its_one_byte_resistance() {
        let flags: u16 = (1 << 2) | (1 << 4) | (1 << 5) | (1 << 6) | (1 << 9);
        let mut d = flags.to_le_bytes().to_vec();
        d.extend(3240u16.to_le_bytes()); // 32.40 km/h
        d.extend(178u16.to_le_bytes()); // 89 rpm
        d.extend([0x10, 0x27, 0x00]); // 10000 m
        d.push(7); // resistance
        d.extend(245i16.to_le_bytes());
        d.push(148);
        let b = parse_indoor_bike(&d).unwrap();
        assert!((b.speed_ms.unwrap() - 9.0).abs() < 1e-9);
        assert_eq!(b.cadence_rpm, Some(89.0));
        assert_eq!(b.distance_m, Some(10000.0));
        assert_eq!(b.power_w, Some(245));
        assert_eq!(b.heart_bpm, Some(148));
    }

    #[test]
    fn a_footpod_running_with_stride_and_distance() {
        let mut d = vec![0b111];
        d.extend((3 * 256u16).to_le_bytes()); // 3 m/s
        d.push(172);
        d.extend(105u16.to_le_bytes()); // 1.05 m
        d.extend(52_345u32.to_le_bytes()); // 5234.5 m
        let f = parse_footpod(&d).unwrap();
        assert_eq!(f.speed_ms, 3.0);
        assert_eq!(f.cadence_spm, 172);
        assert_eq!(f.stride_m, Some(1.05));
        assert_eq!(f.distance_m, Some(5234.5));
        assert_eq!(f.running, Some(true));
        let walk = parse_footpod(&[0, 0x80, 0x01, 110]).unwrap();
        assert_eq!((walk.running, walk.distance_m), (Some(false), None));
    }

    #[test]
    fn cadence_and_speed_from_two_readings_in_a_row() {
        let mut crank = RevRate::new(1024.0, 16);
        let mut d = vec![0b10];
        d.extend(100u16.to_le_bytes());
        d.extend(0u16.to_le_bytes());
        let a = parse_cadence_speed(&d).unwrap().crank.unwrap();
        assert_eq!(crank.push(a), None, "nothing to compare with yet");
        // 3 more revolutions in 2 s: 90 rpm.
        let b = Revolutions {
            count: 103,
            time: 2048,
        };
        assert!((crank.push(b).unwrap() * 60.0 - 90.0).abs() < 1e-9);
    }

    #[test]
    fn counters_and_clocks_wrapping_around_still_give_the_right_rate() {
        let mut crank = RevRate::new(1024.0, 16);
        crank.push(Revolutions {
            count: 65_535,
            time: 65_000,
        });
        // Two revolutions later the count has wrapped to 1, and the clock has wrapped too.
        let r = crank
            .push(Revolutions {
                count: 1,
                time: (65_000u32 + 1024) as u16,
            })
            .unwrap();
        assert!((r - 2.0).abs() < 1e-9);
    }

    #[test]
    fn a_sensor_repeating_itself_means_stopped_after_a_few_readings() {
        let mut w = RevRate::new(1024.0, 32);
        let same = Revolutions {
            count: 500,
            time: 4000,
        };
        w.push(same);
        assert_eq!(w.push(same), None);
        assert_eq!(w.push(same), None);
        assert_eq!(w.push(same), Some(0.0));
    }

    #[test]
    fn a_power_meter_with_balance_and_crank_data() {
        let flags: u16 = 1 | (1 << 5);
        let mut d = flags.to_le_bytes().to_vec();
        d.extend(260i16.to_le_bytes());
        d.push(102); // 51 % right
        d.extend(40u16.to_le_bytes());
        d.extend(10240u16.to_le_bytes());
        let p = parse_power(&d).unwrap();
        assert_eq!(p.power_w, 260);
        assert_eq!(p.balance_pct, Some(51.0));
        assert_eq!(
            p.crank,
            Some(Revolutions {
                count: 40,
                time: 10240
            })
        );
        assert_eq!(p.wheel, None);
    }

    #[test]
    fn a_power_meter_wheel_ticks_twice_as_fine() {
        let flags: u16 = 1 << 4;
        let mut d = flags.to_le_bytes().to_vec();
        d.extend(180i16.to_le_bytes());
        d.extend(1000u32.to_le_bytes());
        d.extend(4096u16.to_le_bytes()); // 2 s in 1/2048 s
        let w = parse_power(&d).unwrap().wheel.unwrap();
        let mut rate = RevRate::new(2048.0, 32);
        rate.push(Revolutions {
            count: 990,
            time: 0,
        });
        assert!(
            (rate.push(w).unwrap() - 5.0).abs() < 1e-9,
            "10 turns in 2 s"
        );
    }
}
