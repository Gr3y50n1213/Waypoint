//! Plain data types shared by parsers, stats and (later) storage.

/// Every sport (ADR 0026), in the order of their numbers: the launch sports 0 to 7, then the
/// rest from 8 (`sports::SPORTS` has one row each, in this order). Numbers never change.
///
/// Stored form: postcard writes an enum as its position, and older apps know only the first
/// eight. So a sport from 8 up is stored as `Other`, with its key in the activity's extras
/// (store.rs); an older app opens it as Other instead of failing, and this one reads the key.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Sport {
    Run,
    Ride,
    Walk,
    Hike,
    Swim,
    Strength,
    Yoga,
    Other,
    Wheelchair,
    InlineSkate,
    Rowing,
    Kayak,
    Canoe,
    Sup,
    Surf,
    SkiAlpine,
    SkiXc,
    Snowboard,
    Snowshoe,
    IceSkate,
    Hiit,
    IndoorRower,
    Elliptical,
    StairStepper,
    Circuit,
    Pilates,
    Stretching,
    Dance,
    Climbing,
    Bouldering,
    Soccer,
    Basketball,
    Tennis,
    Pickleball,
    Badminton,
    Volleyball,
    Golf,
    MartialArts,
    Boxing,
    Vr,
}

const ALL_SPORTS: [Sport; 40] = [
    Sport::Run,
    Sport::Ride,
    Sport::Walk,
    Sport::Hike,
    Sport::Swim,
    Sport::Strength,
    Sport::Yoga,
    Sport::Other,
    Sport::Wheelchair,
    Sport::InlineSkate,
    Sport::Rowing,
    Sport::Kayak,
    Sport::Canoe,
    Sport::Sup,
    Sport::Surf,
    Sport::SkiAlpine,
    Sport::SkiXc,
    Sport::Snowboard,
    Sport::Snowshoe,
    Sport::IceSkate,
    Sport::Hiit,
    Sport::IndoorRower,
    Sport::Elliptical,
    Sport::StairStepper,
    Sport::Circuit,
    Sport::Pilates,
    Sport::Stretching,
    Sport::Dance,
    Sport::Climbing,
    Sport::Bouldering,
    Sport::Soccer,
    Sport::Basketball,
    Sport::Tennis,
    Sport::Pickleball,
    Sport::Badminton,
    Sport::Volleyball,
    Sport::Golf,
    Sport::MartialArts,
    Sport::Boxing,
    Sport::Vr,
];

/// The stored form: the eight sports every app version knows.
#[derive(serde::Serialize, serde::Deserialize)]
enum StoredSport {
    Run,
    Ride,
    Walk,
    Hike,
    Swim,
    Strength,
    Yoga,
    Other,
}

impl serde::Serialize for Sport {
    fn serialize<S: serde::Serializer>(&self, s: S) -> Result<S::Ok, S::Error> {
        let stored = match self {
            Sport::Run => StoredSport::Run,
            Sport::Ride => StoredSport::Ride,
            Sport::Walk => StoredSport::Walk,
            Sport::Hike => StoredSport::Hike,
            Sport::Swim => StoredSport::Swim,
            Sport::Strength => StoredSport::Strength,
            Sport::Yoga => StoredSport::Yoga,
            _ => StoredSport::Other,
        };
        stored.serialize(s)
    }
}

impl<'de> serde::Deserialize<'de> for Sport {
    fn deserialize<D: serde::Deserializer<'de>>(d: D) -> Result<Self, D::Error> {
        Ok(match StoredSport::deserialize(d)? {
            StoredSport::Run => Sport::Run,
            StoredSport::Ride => Sport::Ride,
            StoredSport::Walk => Sport::Walk,
            StoredSport::Hike => Sport::Hike,
            StoredSport::Swim => Sport::Swim,
            StoredSport::Strength => Sport::Strength,
            StoredSport::Yoga => Sport::Yoga,
            StoredSport::Other => Sport::Other,
        })
    }
}

impl Sport {
    /// The sport with this number (0 to 38).
    pub fn from_code(code: u16) -> Option<Sport> {
        ALL_SPORTS.get(code as usize).copied()
    }

    pub fn code(self) -> u16 {
        self as u16
    }

    /// Every sport, by number.
    pub fn all() -> &'static [Sport] {
        &ALL_SPORTS
    }

    /// Stable key ("run", "ski_alpine").
    pub fn key(self) -> &'static str {
        crate::sports::def(self).key
    }

    /// From our key or a word another app or file uses. Unknown words are `Other`.
    pub fn from_type_str(s: &str) -> Sport {
        crate::sports::from_word(s)
    }

    /// Stable lowercase name used when writing files: the old names for the launch sports
    /// (unchanged, so files match what earlier versions wrote), the key for the rest.
    pub fn as_str(self) -> &'static str {
        match self {
            Sport::Run => "running",
            Sport::Ride => "cycling",
            Sport::Walk => "walking",
            Sport::Hike => "hiking",
            Sport::Swim => "swimming",
            Sport::Strength => "strength",
            Sport::Yoga => "yoga",
            Sport::Other => "other",
            s => s.key(),
        }
    }

    /// Stored as Other plus its key (see the type's note).
    pub fn needs_key(self) -> bool {
        self.code() > 7
    }
}

/// One recorded sample. Sensor values are stored exactly as reported (no smoothing).
#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct TrackPoint {
    /// Unix time in milliseconds (UTC).
    pub time_ms: i64,
    /// (latitude, longitude) in degrees; `None` for indoor or treadmill samples.
    pub pos: Option<(f64, f64)>,
    /// Cumulative distance reported by a device or foot pod, in metres.
    pub dist_m: Option<f64>,
    pub ele_m: Option<f64>,
    pub hr_bpm: Option<u16>,
    pub cadence: Option<u16>,
    pub power_w: Option<u16>,
    /// True for the first sample after a pause, a crash-resume or a new GPX/TCX segment.
    /// Distance and quality checks never join a sample to the one before it.
    pub new_segment: bool,
}

/// A height read from a file, kept only if it is a real one: a number, and between the Dead Sea
/// shore and above Everest (-500 to 9,000 m). Files can carry "inf", "NaN" or "1e999", which
/// would make the climb, and the Log built from it, unreadable (full review 2026-11-17).
pub fn real_height(v: f64) -> Option<f64> {
    (v.is_finite() && (-500.0..=9_000.0).contains(&v)).then_some(v)
}

/// A distance read from a file, kept only if it is a real one: a number from 0 to 10,000 km.
pub fn real_distance(v: f64) -> Option<f64> {
    (v.is_finite() && (0.0..=10_000_000.0).contains(&v)).then_some(v)
}

/// A heart rate read from a file, kept only if a person could have it: 20 to 250 bpm. Files
/// can carry 0 for "no reading" or 255 and 65535 for "invalid" (review LOW 2026-11-25).
pub fn real_heart_rate(v: f64) -> Option<u16> {
    (v.is_finite() && (20.0..=250.0).contains(&v)).then_some(v.round() as u16)
}

/// A cadence read from a file (steps, strokes or pedal turns a minute): 0 to 300.
pub fn real_cadence(v: f64) -> Option<u16> {
    (v.is_finite() && (0.0..=300.0).contains(&v)).then_some(v.round() as u16)
}

/// Power read from a file: 0 to 3,000 W (above any sprinter's peak).
pub fn real_power(v: f64) -> Option<u16> {
    (v.is_finite() && (0.0..=3_000.0).contains(&v)).then_some(v.round() as u16)
}

impl TrackPoint {
    pub fn new(time_ms: i64, lat: f64, lon: f64) -> Self {
        Self {
            time_ms,
            pos: Some((lat, lon)),
            dist_m: None,
            ele_m: None,
            hr_bpm: None,
            cadence: None,
            power_w: None,
            new_segment: false,
        }
    }
}

#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct Activity {
    pub name: String,
    pub sport: Sport,
    pub points: Vec<TrackPoint>,
}

impl TrackPoint {
    /// A sample with a time but no position (treadmill, trainer, manual).
    pub fn without_position(time_ms: i64) -> Self {
        let mut p = Self::new(time_ms, 0.0, 0.0);
        p.pos = None;
        p
    }
}

/// Extra information stored with an activity that is not part of the recorded data itself.
#[derive(Debug, Clone, Default, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct ActivityMeta {
    /// Entered by hand (no sensor or GPS data): never used for records, splits or quality checks.
    pub manual: bool,
    pub notes: String,
    /// Where an imported activity came from, as the person knows it ("Samsung Health",
    /// "Fitbit"); empty for one recorded or entered here.
    #[serde(default)]
    pub source: String,
    /// The activity's id where it came from ("hc:<Health Connect record id>"), so the same
    /// workout is never imported twice.
    #[serde(default)]
    pub source_id: String,
    /// Other copies of this same workout that were joined into it (their source ids): never
    /// brought in again as a second entry (same.rs).
    #[serde(default)]
    pub also_from: Vec<String>,
    /// How hard it felt, 1 (very easy) to 10 (maximal) on the Borg CR-10 scale, if the person
    /// said; training load uses it when there is no heart rate (session RPE, docs/metrics.md).
    #[serde(default)]
    pub effort: Option<u8>,
    /// Kept in the stored activity's extras, not in this struct's stored layout (ADR 0026:
    /// the layout must never grow again, or older rows stop reading).
    #[serde(skip)]
    pub extra: MetaExtra,
}

/// What an activity keeps in its extras section (store.rs). New data goes here, never into
/// the stored fields of [`ActivityMeta`].
/// A swim in a pool, typed in afterwards (phones cannot count laps in a pool). The distance is
/// laps times the pool's length, so it is exact as long as the laps are.
#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize, Default)]
pub struct PoolSwim {
    /// 25, 50, 22.86 (25 yd) or another length.
    pub length_m: f64,
    pub laps: u32,
    /// "freestyle", "breaststroke", "backstroke", "butterfly", "mixed", or empty.
    pub stroke: String,
}

impl PoolSwim {
    pub const V1: u8 = 1;

    pub fn distance_m(&self) -> f64 {
        self.length_m * f64::from(self.laps)
    }

    /// Sensible bounds: a real pool, a real number of laps, a known stroke.
    pub fn is_valid(&self) -> bool {
        self.length_m.is_finite()
            && (10.0..=100.0).contains(&self.length_m)
            && (1..=2000).contains(&self.laps)
            && matches!(
                self.stroke.as_str(),
                "" | "freestyle" | "breaststroke" | "backstroke" | "butterfly" | "mixed"
            )
    }

    pub fn encode(&self) -> Vec<u8> {
        let mut out = vec![Self::V1];
        out.extend(postcard::to_allocvec(self).unwrap_or_default());
        out
    }

    pub fn decode(bytes: &[u8]) -> Option<PoolSwim> {
        match bytes.split_first() {
            Some((&Self::V1, rest)) => postcard::from_bytes(rest).ok(),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Default, PartialEq)]
pub struct MetaExtra {
    /// The sport's variant key ("trail", "pool", "ebike"); empty for none.
    pub variant: String,
    /// The name a person gave an Other activity ("Fencing"); empty for none.
    pub own_name: String,
    /// A strength workout's exercises and sets (workout.rs).
    pub workout: Option<crate::workout::WorkoutLog>,
    /// A pool swim: the pool, the laps and the main stroke (Stage 5, plan section 7).
    pub pool: Option<PoolSwim>,
    /// When the details this activity carries were last written on a phone (plan-e2.md): a
    /// details item older than this is not applied over them. Stamped by the store on every write.
    pub details_ms: Option<i64>,
    /// Tags this version does not know, kept as they were so a newer app's data survives.
    pub unknown: Vec<(u16, Vec<u8>)>,
}
