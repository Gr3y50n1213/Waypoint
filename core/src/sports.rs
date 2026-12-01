//! The sport table (ADR 0026, docs/plan-stage5.md sections 3 and 3a): one row per sport, read by
//! the app (as JSON), the bridge, the file formats and the server. Numbers never change: 0 to 7
//! are the launch sports, new sports take 8 up, in the order of [`crate::model::Sport`].
//!
//! Honesty rules live here as data: what each sport can measure, which calorie formula applies
//! (Compendium of Physical Activities 2024 codes, or a measured study where it has none), and the
//! fastest speed a person reaches in it (to flag GPS glitches).

use crate::model::Sport;

#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Group {
    OnFoot,
    Wheels,
    Water,
    Snow,
    Gym,
    MindBody,
    Climbing,
    TeamRacket,
    Other,
}

impl Group {
    pub fn name(self) -> &'static str {
        match self {
            Group::OnFoot => "On foot",
            Group::Wheels => "Wheels",
            Group::Water => "Water",
            Group::Snow => "Snow and ice",
            Group::Gym => "Gym and machines",
            Group::MindBody => "Mind and body",
            Group::Climbing => "Climbing",
            Group::TeamRacket => "Team and racket",
            Group::Other => "Other",
        }
    }
}

/// How a sport records: with GPS outdoors, indoors without GPS, or either (an Indoors switch).
#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Records {
    Gps,
    Indoor,
    Either,
}

/// The number shown largest while recording and first in summaries.
#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Main {
    /// Time per km or mile.
    Pace,
    /// Time per 500 m (rowing).
    Pace500,
    /// Time per 100 m or 100 yd (swimming).
    Pace100,
    Speed,
    Time,
}

/// Where a sport's distance can honestly come from.
#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Distance {
    /// GPS outdoors (and a sensor or the phone's steps indoors, as Run and Walk do now).
    Gps,
    /// Only from a machine over Bluetooth (FTMS); none without one.
    Machine,
    /// GPS works, but a court is too small for it to measure honestly: not shown.
    Court,
    /// Not a sport that covers ground.
    None,
}

/// How calories are estimated when there is no usable heart rate (or heart rate does not apply).
#[derive(Debug, Clone, Copy, PartialEq, serde::Serialize)]
#[serde(rename_all = "snake_case", tag = "kind")]
pub enum Calories {
    /// ACSM running equation (distance, climb, time).
    AcsmRun,
    /// ACSM walking equation (walking and hiking).
    AcsmWalk,
    /// Compendium cycling bands by speed, plus the climb.
    Ride,
    /// Swimming by stroke and pace (pool details), freestyle bands otherwise.
    Swim,
    /// A Compendium value for the time spent.
    Met { met: f64 },
    /// Compendium values by average speed: the first band whose upper bound (km/h) is above the
    /// speed; `top` above the last band. `indoor` when there is no speed.
    MetBySpeed {
        bands: &'static [(f64, f64)],
        top: f64,
        indoor: f64,
    },
    /// Only from heart rate (Other): no honest figure without it.
    HeartRateOnly,
}

#[derive(Debug, Clone, Copy, PartialEq, serde::Serialize)]
pub struct Variant {
    pub key: &'static str,
    pub name: &'static str,
    /// Recorded indoors (no GPS).
    pub indoor: bool,
    /// FIT sport and sub-sport numbers for this variant.
    pub fit: (u8, u8),
    /// Overrides the sport's calorie basis for this variant.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub met: Option<f64>,
}

#[derive(Debug, Clone, Copy, PartialEq, serde::Serialize)]
pub struct SportDef {
    pub code: u16,
    pub key: &'static str,
    pub name: &'static str,
    pub group: Group,
    /// Name of its gear icon in the app (`WpIcons`).
    pub icon: &'static str,
    pub records: Records,
    pub main: Main,
    pub distance: Distance,
    /// Show the climb (gain); false for downhill sports, which show descent.
    pub climb: bool,
    /// Show descent, runs and lifts (downhill skiing, snowboarding).
    pub downhill: bool,
    pub auto_pause: bool,
    /// Fastest believable speed between two samples, m/s: faster is flagged as a GPS jump.
    pub jump_ms: f64,
    pub calories: Calories,
    /// Compendium codes (or study) behind [`Self::calories`], for `metrics.md` and the app.
    pub calorie_source: &'static str,
    /// The heart-rate calorie formula (Keytel 2005) applies: steady aerobic sports only.
    pub hr_calories: bool,
    /// Training Load per minute when nothing was measured (low on purpose).
    pub load: f64,
    /// Personal bests by distance are kept (trustworthy GPS distance).
    pub bests: bool,
    /// Can make and post segment efforts (once the server knows the sport).
    pub segments: bool,
    pub variants: &'static [Variant],
    /// FIT sport and sub-sport numbers (FIT profile, as in the fitparser crate).
    pub fit: (u8, u8),
    /// Health Connect exercise type (the `EXERCISE_TYPE_` constant without its prefix).
    pub health_connect: &'static str,
    /// The TCX Sport attribute: TCX knows only Running, Biking and Other.
    pub tcx: &'static str,
    /// Strava activity types (lower case, no spaces) that import as this sport.
    pub strava: &'static [&'static str],
    /// Other words people search for or files use.
    pub aliases: &'static [&'static str],
}

const NO_VARIANTS: &[Variant] = &[];

macro_rules! v {
    ($key:expr, $name:expr, $indoor:expr, $fit:expr) => {
        Variant {
            key: $key,
            name: $name,
            indoor: $indoor,
            fit: $fit,
            met: None,
        }
    };
    ($key:expr, $name:expr, $indoor:expr, $fit:expr, $met:expr) => {
        Variant {
            key: $key,
            name: $name,
            indoor: $indoor,
            fit: $fit,
            met: Some($met),
        }
    };
}

/// Every sport, by number. `SPORTS[n].code == n` (checked by a test).
pub static SPORTS: &[SportDef] = &[
    SportDef {
        code: 0,
        key: "run",
        name: "Run",
        group: Group::OnFoot,
        icon: "run",
        records: Records::Either,
        main: Main::Pace,
        distance: Distance::Gps,
        climb: true,
        downhill: false,
        auto_pause: true,
        jump_ms: 12.0,
        calories: Calories::AcsmRun,
        calorie_source: "ACSM running equation",
        hr_calories: true,
        load: 1.0,
        bests: true,
        segments: true,
        variants: &[
            v!("road", "Road", false, (1, 0)),
            v!("trail", "Trail", false, (1, 3)),
            v!("treadmill", "Treadmill", true, (1, 1)),
        ],
        fit: (1, 0),
        health_connect: "RUNNING",
        tcx: "Running",
        strava: &["run", "trailrun", "virtualrun", "treadmill"],
        aliases: &["running", "trail_running", "jog", "jogging", "9"],
    },
    SportDef {
        code: 1,
        key: "ride",
        name: "Ride",
        group: Group::Wheels,
        icon: "ride",
        records: Records::Either,
        main: Main::Speed,
        distance: Distance::Gps,
        climb: true,
        downhill: false,
        auto_pause: true,
        jump_ms: 25.0,
        calories: Calories::Ride,
        calorie_source: "Compendium cycling by speed (01010 to 01066), plus the climb",
        hr_calories: true,
        load: 0.9,
        bests: true,
        segments: true,
        variants: &[
            v!("road", "Road", false, (2, 7)),
            v!("gravel", "Gravel", false, (2, 46)),
            v!("mountain", "Mountain", false, (2, 8)),
            v!("ebike", "E-bike", false, (21, 0)),
            v!("indoor", "Indoor", true, (2, 6)),
        ],
        fit: (2, 0),
        health_connect: "BIKING",
        tcx: "Biking",
        strava: &[
            "ride", "virtualride", "ebikeride", "emountainbikeride", "mountainbikeride",
            "gravelride", "velomobile", "handcycle",
        ],
        aliases: &["biking", "cycling", "bike", "bicycle", "1"],
    },
    SportDef {
        code: 2,
        key: "walk",
        name: "Walk",
        group: Group::OnFoot,
        icon: "walk",
        records: Records::Either,
        main: Main::Pace,
        distance: Distance::Gps,
        climb: true,
        downhill: false,
        auto_pause: true,
        jump_ms: 4.0,
        calories: Calories::AcsmWalk,
        calorie_source: "ACSM walking equation",
        hr_calories: true,
        load: 0.5,
        bests: true,
        segments: true,
        variants: NO_VARIANTS,
        fit: (11, 0),
        health_connect: "WALKING",
        tcx: "Other",
        strava: &["walk"],
        aliases: &["walking", "10"],
    },
    SportDef {
        code: 3,
        key: "hike",
        name: "Hike",
        group: Group::OnFoot,
        icon: "hike",
        records: Records::Either,
        main: Main::Pace,
        distance: Distance::Gps,
        climb: true,
        downhill: false,
        auto_pause: true,
        jump_ms: 4.0,
        calories: Calories::AcsmWalk,
        calorie_source: "ACSM walking equation",
        hr_calories: true,
        load: 0.8,
        bests: true,
        segments: true,
        variants: NO_VARIANTS,
        fit: (17, 0),
        health_connect: "HIKING",
        tcx: "Other",
        strava: &["hike"],
        aliases: &["hiking", "11"],
    },
    SportDef {
        code: 4,
        key: "swim",
        name: "Swim",
        group: Group::Water,
        icon: "swim",
        records: Records::Either,
        main: Main::Pace100,
        distance: Distance::Gps,
        climb: false,
        downhill: false,
        auto_pause: false,
        jump_ms: 4.0,
        calories: Calories::Swim,
        calorie_source: "Compendium swimming by stroke and pace (18240 to 18294)",
        hr_calories: false,
        load: 1.0,
        bests: true,
        segments: false,
        variants: &[
            v!("pool", "Pool", true, (5, 17)),
            v!("open_water", "Open water", false, (5, 18)),
        ],
        fit: (5, 0),
        health_connect: "SWIMMING_OPEN_WATER",
        tcx: "Other",
        strava: &["swim"],
        aliases: &["swimming"],
    },
    SportDef {
        code: 5,
        key: "strength",
        name: "Strength",
        group: Group::Gym,
        icon: "strength",
        records: Records::Indoor,
        main: Main::Time,
        distance: Distance::None,
        climb: false,
        downhill: false,
        auto_pause: false,
        jump_ms: 30.0,
        calories: Calories::Met { met: 3.5 },
        calorie_source: "Compendium 02054: multiple exercises, 8 to 15 reps, rests included",
        hr_calories: false,
        load: 0.7,
        bests: false,
        segments: false,
        variants: NO_VARIANTS,
        fit: (10, 20),
        health_connect: "STRENGTH_TRAINING",
        tcx: "Other",
        strava: &["weighttraining"],
        aliases: &["strength_training", "weight_training", "weights", "gym", "lifting"],
    },
    SportDef {
        code: 6,
        key: "yoga",
        name: "Yoga and mobility",
        group: Group::MindBody,
        icon: "yoga",
        records: Records::Indoor,
        main: Main::Time,
        distance: Distance::None,
        climb: false,
        downhill: false,
        auto_pause: false,
        jump_ms: 30.0,
        calories: Calories::Met { met: 2.3 },
        calorie_source: "Compendium 02175: yoga, general",
        hr_calories: false,
        load: 0.3,
        bests: false,
        segments: false,
        variants: NO_VARIANTS,
        fit: (10, 43),
        health_connect: "YOGA",
        tcx: "Other",
        strava: &["yoga"],
        aliases: &["mobility"],
    },
    SportDef {
        code: 7,
        key: "other",
        name: "Other",
        group: Group::Other,
        icon: "other",
        records: Records::Either,
        main: Main::Time,
        distance: Distance::Gps,
        climb: true,
        downhill: false,
        auto_pause: false,
        jump_ms: 30.0,
        calories: Calories::HeartRateOnly,
        calorie_source: "Heart rate only: nothing else is known about the activity",
        hr_calories: true,
        load: 0.7,
        bests: false,
        segments: false,
        variants: NO_VARIANTS,
        fit: (0, 0),
        health_connect: "OTHER_WORKOUT",
        tcx: "Other",
        strava: &["workout"],
        aliases: &["generic", "workout"],
    },
    SportDef {
        code: 8,
        key: "wheelchair",
        name: "Wheelchair",
        group: Group::Wheels,
        icon: "wheelchair",
        records: Records::Either,
        main: Main::Speed,
        distance: Distance::Gps,
        climb: true,
        downhill: false,
        auto_pause: true,
        jump_ms: 15.0,
        calories: Calories::MetBySpeed {
            bands: &[(3.4, 2.9), (5.0, 3.8), (7.0, 4.3), (10.0, 5.9)],
            top: 7.9,
            indoor: 2.9,
        },
        calorie_source: "2024 Wheelchair Compendium by speed: 90635, 90156, 90157, 90159, 90160 (racing)",
        hr_calories: false,
        load: 0.5,
        bests: false,
        segments: true,
        variants: &[
            v!("outdoor", "Outdoor", false, (65, 0)),
            v!("indoor", "Indoor", true, (65, 86)),
            v!("racing", "Racing", false, (66, 0)),
        ],
        fit: (65, 0),
        health_connect: "WHEELCHAIR",
        tcx: "Other",
        strava: &["wheelchair"],
        aliases: &["wheelchair_push_walk", "wheelchair_push_run", "wheeling", "push"],
    },
    SportDef {
        code: 9,
        key: "inline_skate",
        name: "Inline skate",
        group: Group::Wheels,
        icon: "inlineSkate",
        records: Records::Gps,
        main: Main::Speed,
        distance: Distance::Gps,
        climb: true,
        downhill: false,
        auto_pause: true,
        jump_ms: 20.0,
        calories: Calories::MetBySpeed {
            bands: &[(12.0, 7.0), (16.0, 7.5), (19.4, 9.8), (22.8, 12.3)],
            top: 15.5,
            indoor: 7.0,
        },
        calorie_source: "Compendium by speed: 15590, 15591, 15592, 15593, 15594",
        hr_calories: true,
        load: 0.9,
        bests: false,
        segments: true,
        variants: NO_VARIANTS,
        fit: (30, 0),
        health_connect: "SKATING",
        tcx: "Other",
        strava: &["inlineskate", "rollerski"],
        aliases: &["inline_skating", "rollerblading", "rollerblade", "roller skate", "skating"],
    },
    SportDef {
        code: 10,
        key: "rowing",
        name: "Rowing",
        group: Group::Water,
        icon: "rowing",
        records: Records::Gps,
        main: Main::Pace500,
        distance: Distance::Gps,
        climb: false,
        downhill: false,
        auto_pause: true,
        jump_ms: 8.0,
        calories: Calories::MetBySpeed {
            bands: &[(6.4, 3.5), (9.6, 5.8)],
            top: 12.0,
            indoor: 3.5,
        },
        calorie_source: "Compendium by speed: 18070, 18050, 18080 (crew or sculling)",
        hr_calories: true,
        load: 0.9,
        bests: false,
        segments: true,
        variants: NO_VARIANTS,
        fit: (15, 0),
        health_connect: "ROWING",
        tcx: "Other",
        strava: &["rowing"],
        aliases: &["row", "sculling", "crew", "boat"],
    },
    SportDef {
        code: 11,
        key: "kayak",
        name: "Kayak",
        group: Group::Water,
        icon: "kayak",
        records: Records::Gps,
        main: Main::Speed,
        distance: Distance::Gps,
        climb: false,
        downhill: false,
        auto_pause: true,
        jump_ms: 8.0,
        calories: Calories::MetBySpeed {
            bands: &[(6.4, 3.5), (9.6, 5.0)],
            top: 12.5,
            indoor: 5.0,
        },
        calorie_source: "Compendium by speed: 18070, 18100, 18060",
        hr_calories: true,
        load: 0.6,
        bests: false,
        segments: true,
        variants: NO_VARIANTS,
        fit: (41, 0),
        health_connect: "PADDLING",
        tcx: "Other",
        strava: &["kayaking"],
        aliases: &["kayaking", "paddling", "sea kayak"],
    },
    SportDef {
        code: 12,
        key: "canoe",
        name: "Canoe",
        group: Group::Water,
        icon: "canoe",
        records: Records::Gps,
        main: Main::Speed,
        distance: Distance::Gps,
        climb: false,
        downhill: false,
        auto_pause: true,
        jump_ms: 7.0,
        calories: Calories::MetBySpeed {
            bands: &[(6.4, 2.8), (9.6, 5.8)],
            top: 12.5,
            indoor: 2.8,
        },
        calorie_source: "Compendium by speed: 18040, 18050, 18060",
        hr_calories: true,
        load: 0.4,
        bests: false,
        segments: true,
        variants: NO_VARIANTS,
        fit: (88, 0),
        health_connect: "PADDLING",
        tcx: "Other",
        strava: &["canoeing"],
        aliases: &["canoeing"],
    },
    SportDef {
        code: 13,
        key: "sup",
        name: "Stand-up paddle",
        group: Group::Water,
        icon: "paddleBoard",
        records: Records::Gps,
        main: Main::Speed,
        distance: Distance::Gps,
        climb: false,
        downhill: false,
        auto_pause: true,
        jump_ms: 5.0,
        calories: Calories::Met { met: 6.5 },
        calorie_source: "Compendium 18224: stand-up paddle boarding, general",
        hr_calories: true,
        load: 0.8,
        bests: false,
        segments: true,
        variants: NO_VARIANTS,
        fit: (37, 0),
        health_connect: "PADDLING",
        tcx: "Other",
        strava: &["standuppaddling"],
        aliases: &["stand_up_paddleboarding", "paddleboard", "paddle board", "SUP"],
    },
    SportDef {
        code: 14,
        key: "surf",
        name: "Surf",
        group: Group::Water,
        icon: "surf",
        records: Records::Gps,
        main: Main::Time,
        distance: Distance::Gps,
        climb: false,
        downhill: false,
        auto_pause: false,
        jump_ms: 15.0,
        calories: Calories::Met { met: 3.0 },
        calorie_source: "Compendium 18220: surfing, general (includes waiting for waves)",
        hr_calories: false,
        load: 0.4,
        bests: false,
        segments: false,
        variants: NO_VARIANTS,
        fit: (38, 0),
        health_connect: "SURFING",
        tcx: "Other",
        strava: &["surfing", "kitesurf", "windsurf"],
        aliases: &["surfing", "bodyboard"],
    },
    SportDef {
        code: 15,
        key: "ski_alpine",
        name: "Downhill ski",
        group: Group::Snow,
        icon: "skiAlpine",
        records: Records::Gps,
        main: Main::Speed,
        distance: Distance::Gps,
        climb: false,
        downhill: true,
        auto_pause: false,
        jump_ms: 45.0,
        calories: Calories::Met { met: 6.3 },
        calorie_source: "Compendium 19160: downhill skiing or snowboarding, moderate, active time only (lifts left out)",
        hr_calories: false,
        load: 0.8,
        bests: false,
        segments: false,
        variants: NO_VARIANTS,
        fit: (13, 0),
        health_connect: "SKIING",
        tcx: "Other",
        strava: &["alpineski", "backcountryski"],
        aliases: &["alpine_skiing", "skiing", "downhill", "alpine"],
    },
    SportDef {
        code: 16,
        key: "ski_xc",
        name: "Cross-country ski",
        group: Group::Snow,
        icon: "skiXc",
        records: Records::Gps,
        main: Main::Speed,
        distance: Distance::Gps,
        climb: true,
        downhill: false,
        auto_pause: true,
        jump_ms: 20.0,
        calories: Calories::MetBySpeed {
            bands: &[(6.4, 6.8), (8.0, 8.5), (12.7, 11.3), (19.2, 14.0)],
            top: 16.0,
            indoor: 8.5,
        },
        calorie_source: "Compendium by speed: 19080, 19090, 19100, 19110, 19112",
        hr_calories: true,
        load: 1.0,
        bests: false,
        segments: true,
        variants: NO_VARIANTS,
        fit: (12, 0),
        health_connect: "SKIING",
        tcx: "Other",
        strava: &["nordicski"],
        aliases: &["cross_country_skiing", "nordic", "XC", "skate ski"],
    },
    SportDef {
        code: 17,
        key: "snowboard",
        name: "Snowboard",
        group: Group::Snow,
        icon: "snowboard",
        records: Records::Gps,
        main: Main::Speed,
        distance: Distance::Gps,
        climb: false,
        downhill: true,
        auto_pause: false,
        jump_ms: 40.0,
        calories: Calories::Met { met: 6.3 },
        calorie_source: "Compendium 19160: downhill skiing or snowboarding, moderate, active time only (lifts left out)",
        hr_calories: false,
        load: 0.8,
        bests: false,
        segments: false,
        variants: NO_VARIANTS,
        fit: (14, 0),
        health_connect: "SNOWBOARDING",
        tcx: "Other",
        strava: &["snowboard"],
        aliases: &["snowboarding"],
    },
    SportDef {
        code: 18,
        key: "snowshoe",
        name: "Snowshoe",
        group: Group::Snow,
        icon: "snowshoe",
        records: Records::Gps,
        main: Main::Pace,
        distance: Distance::Gps,
        climb: true,
        downhill: false,
        auto_pause: true,
        jump_ms: 4.0,
        calories: Calories::Met { met: 5.3 },
        calorie_source: "Compendium 19190: snowshoeing, moderate effort",
        hr_calories: true,
        load: 0.7,
        bests: false,
        segments: true,
        variants: NO_VARIANTS,
        fit: (35, 0),
        health_connect: "SNOWSHOEING",
        tcx: "Other",
        strava: &["snowshoe"],
        aliases: &["snowshoeing"],
    },
    SportDef {
        code: 19,
        key: "ice_skate",
        name: "Ice skate",
        group: Group::Snow,
        icon: "iceSkate",
        records: Records::Either,
        main: Main::Speed,
        distance: Distance::Gps,
        climb: false,
        downhill: false,
        auto_pause: true,
        jump_ms: 20.0,
        calories: Calories::MetBySpeed { bands: &[(14.5, 5.5)], top: 9.0, indoor: 7.0 },
        calorie_source: "Compendium by speed: 19020, 19040; indoors 19030",
        hr_calories: true,
        load: 0.9,
        bests: false,
        segments: true,
        variants: NO_VARIANTS,
        fit: (33, 0),
        health_connect: "ICE_SKATING",
        tcx: "Other",
        strava: &["iceskate"],
        aliases: &["ice_skating", "skating"],
    },
    SportDef {
        code: 20,
        key: "hiit",
        name: "HIIT",
        group: Group::Gym,
        icon: "hiit",
        records: Records::Indoor,
        main: Main::Time,
        distance: Distance::None,
        climb: false,
        downhill: false,
        auto_pause: false,
        jump_ms: 30.0,
        calories: Calories::Met { met: 7.0 },
        calorie_source: "Compendium 02210: high-intensity interval training, moderate",
        hr_calories: true,
        load: 0.9,
        bests: false,
        segments: false,
        variants: NO_VARIANTS,
        fit: (62, 0),
        health_connect: "HIGH_INTENSITY_INTERVAL_TRAINING",
        tcx: "Other",
        strava: &["highintensityintervaltraining"],
        aliases: &["high intensity interval training", "intervals", "tabata", "jump rope"],
    },
    SportDef {
        code: 21,
        key: "indoor_rower",
        name: "Indoor rower",
        group: Group::Gym,
        icon: "indoorRower",
        records: Records::Indoor,
        main: Main::Pace500,
        distance: Distance::Machine,
        climb: false,
        downhill: false,
        auto_pause: false,
        jump_ms: 30.0,
        calories: Calories::Met { met: 7.3 },
        calorie_source: "Compendium 02070 (general); by machine power: 02071 to 02074",
        hr_calories: true,
        load: 0.9,
        bests: false,
        segments: false,
        variants: NO_VARIANTS,
        fit: (4, 14),
        health_connect: "ROWING_MACHINE",
        tcx: "Other",
        strava: &["rowingmachine"],
        aliases: &["indoor_rowing", "rowing machine", "erg", "ergometer", "rower"],
    },
    SportDef {
        code: 22,
        key: "elliptical",
        name: "Elliptical",
        group: Group::Gym,
        icon: "elliptical",
        records: Records::Indoor,
        main: Main::Time,
        distance: Distance::Machine,
        climb: false,
        downhill: false,
        auto_pause: false,
        jump_ms: 30.0,
        calories: Calories::Met { met: 5.0 },
        calorie_source: "Compendium 02048: elliptical trainer, moderate",
        hr_calories: true,
        load: 0.6,
        bests: false,
        segments: false,
        variants: NO_VARIANTS,
        fit: (4, 15),
        health_connect: "ELLIPTICAL",
        tcx: "Other",
        strava: &["elliptical"],
        aliases: &["cross trainer", "crosstrainer"],
    },
    SportDef {
        code: 23,
        key: "stair_stepper",
        name: "Stair stepper",
        group: Group::Gym,
        icon: "stairStepper",
        records: Records::Indoor,
        main: Main::Time,
        distance: Distance::None,
        climb: false,
        downhill: false,
        auto_pause: false,
        jump_ms: 30.0,
        calories: Calories::Met { met: 9.3 },
        calorie_source: "Compendium 02065: stair treadmill, general",
        hr_calories: true,
        load: 1.0,
        bests: false,
        segments: false,
        variants: NO_VARIANTS,
        fit: (4, 16),
        health_connect: "STAIR_CLIMBING_MACHINE",
        tcx: "Other",
        strava: &["stairstepper"],
        aliases: &["stair_climbing", "stairmaster", "stairs", "step machine"],
    },
    SportDef {
        code: 24,
        key: "circuit",
        name: "Circuit training",
        group: Group::Gym,
        icon: "circuit",
        records: Records::Indoor,
        main: Main::Time,
        distance: Distance::None,
        climb: false,
        downhill: false,
        auto_pause: false,
        jump_ms: 30.0,
        calories: Calories::Met { met: 5.0 },
        calorie_source: "Compendium 02035: circuit training, moderate",
        hr_calories: true,
        load: 0.6,
        bests: false,
        segments: false,
        variants: NO_VARIANTS,
        fit: (10, 26),
        health_connect: "CALISTHENICS",
        tcx: "Other",
        strava: &["crossfit"],
        aliases: &["cardio_training", "circuit", "bootcamp", "kettlebell", "functional"],
    },
    SportDef {
        code: 25,
        key: "pilates",
        name: "Pilates",
        group: Group::MindBody,
        icon: "pilates",
        records: Records::Indoor,
        main: Main::Time,
        distance: Distance::None,
        climb: false,
        downhill: false,
        auto_pause: false,
        jump_ms: 30.0,
        calories: Calories::Met { met: 2.8 },
        calorie_source: "Compendium 02105: Pilates, general",
        hr_calories: false,
        load: 0.4,
        bests: false,
        segments: false,
        variants: NO_VARIANTS,
        fit: (10, 44),
        health_connect: "PILATES",
        tcx: "Other",
        strava: &["pilates"],
        aliases: &["reformer"],
    },
    SportDef {
        code: 26,
        key: "stretching",
        name: "Stretching",
        group: Group::MindBody,
        icon: "stretching",
        records: Records::Indoor,
        main: Main::Time,
        distance: Distance::None,
        climb: false,
        downhill: false,
        auto_pause: false,
        jump_ms: 30.0,
        calories: Calories::Met { met: 2.3 },
        calorie_source: "Compendium 02101: stretching, mild",
        hr_calories: false,
        load: 0.3,
        bests: false,
        segments: false,
        variants: NO_VARIANTS,
        fit: (10, 19),
        health_connect: "STRETCHING",
        tcx: "Other",
        strava: &[],
        aliases: &["flexibility_training", "flexibility", "foam rolling", "cool down"],
    },
    SportDef {
        code: 27,
        key: "dance",
        name: "Dance",
        group: Group::MindBody,
        icon: "dance",
        records: Records::Indoor,
        main: Main::Time,
        distance: Distance::None,
        climb: false,
        downhill: false,
        auto_pause: false,
        jump_ms: 30.0,
        calories: Calories::Met { met: 5.0 },
        calorie_source: "Compendium 03010: dance class or rehearsal",
        hr_calories: true,
        load: 0.6,
        bests: false,
        segments: false,
        variants: NO_VARIANTS,
        fit: (83, 0),
        health_connect: "DANCING",
        tcx: "Other",
        strava: &["dance"],
        aliases: &["dancing", "zumba", "ballet", "salsa"],
    },
    SportDef {
        code: 28,
        key: "climbing",
        name: "Rock climbing",
        group: Group::Climbing,
        icon: "climbing",
        records: Records::Indoor,
        main: Main::Time,
        distance: Distance::None,
        climb: false,
        downhill: false,
        auto_pause: false,
        jump_ms: 30.0,
        calories: Calories::Met { met: 5.8 },
        calorie_source: "Compendium 15537: rock climbing, low to moderate difficulty (rests and belaying not separated)",
        hr_calories: false,
        load: 0.7,
        bests: false,
        segments: false,
        variants: &[
            v!("outdoor", "Outdoor", false, (31, 0)),
            v!("indoor", "Indoor wall", true, (31, 68)),
        ],
        fit: (31, 0),
        health_connect: "ROCK_CLIMBING",
        tcx: "Other",
        strava: &["rockclimbing"],
        aliases: &["rock_climbing", "climb", "sport climbing", "top rope", "lead"],
    },
    SportDef {
        code: 29,
        key: "bouldering",
        name: "Bouldering",
        group: Group::Climbing,
        icon: "bouldering",
        records: Records::Indoor,
        main: Main::Time,
        distance: Distance::None,
        climb: false,
        downhill: false,
        auto_pause: false,
        jump_ms: 30.0,
        calories: Calories::Met { met: 8.8 },
        calorie_source: "Compendium 15534: rock climbing, free boulder (rests between problems not separated)",
        hr_calories: false,
        load: 0.7,
        bests: false,
        segments: false,
        variants: NO_VARIANTS,
        fit: (31, 69),
        health_connect: "ROCK_CLIMBING",
        tcx: "Other",
        strava: &[],
        aliases: &["boulder", "climbing gym"],
    },
    SportDef {
        code: 30,
        key: "soccer",
        name: "Soccer",
        group: Group::TeamRacket,
        icon: "soccer",
        records: Records::Either,
        main: Main::Time,
        distance: Distance::Gps,
        climb: false,
        downhill: false,
        auto_pause: false,
        jump_ms: 12.0,
        calories: Calories::Met { met: 7.0 },
        calorie_source: "Compendium 15610: soccer, casual",
        hr_calories: true,
        load: 0.9,
        bests: false,
        segments: false,
        variants: NO_VARIANTS,
        fit: (7, 0),
        health_connect: "SOCCER",
        tcx: "Other",
        strava: &["soccer"],
        aliases: &["football", "futsal"],
    },
    SportDef {
        code: 31,
        key: "basketball",
        name: "Basketball",
        group: Group::TeamRacket,
        icon: "basketball",
        records: Records::Indoor,
        main: Main::Time,
        distance: Distance::Court,
        climb: false,
        downhill: false,
        auto_pause: false,
        jump_ms: 12.0,
        calories: Calories::Met { met: 7.5 },
        calorie_source: "Compendium 15055: basketball, general",
        hr_calories: true,
        load: 0.9,
        bests: false,
        segments: false,
        variants: NO_VARIANTS,
        fit: (6, 0),
        health_connect: "BASKETBALL",
        tcx: "Other",
        strava: &["basketball"],
        aliases: &["hoops"],
    },
    SportDef {
        code: 32,
        key: "tennis",
        name: "Tennis",
        group: Group::TeamRacket,
        icon: "tennis",
        records: Records::Indoor,
        main: Main::Time,
        distance: Distance::Court,
        climb: false,
        downhill: false,
        auto_pause: false,
        jump_ms: 12.0,
        calories: Calories::Met { met: 6.8 },
        calorie_source: "Compendium 15675: tennis, general, moderate",
        hr_calories: true,
        load: 0.8,
        bests: false,
        segments: false,
        variants: NO_VARIANTS,
        fit: (8, 0),
        health_connect: "TENNIS",
        tcx: "Other",
        strava: &["tennis"],
        aliases: &["padel", "squash"],
    },
    SportDef {
        code: 33,
        key: "pickleball",
        name: "Pickleball",
        group: Group::TeamRacket,
        icon: "pickleball",
        records: Records::Indoor,
        main: Main::Time,
        distance: Distance::Court,
        climb: false,
        downhill: false,
        auto_pause: false,
        jump_ms: 12.0,
        calories: Calories::Met { met: 4.1 },
        calorie_source: "Measured in players: Smith and others 2018, International Journal of Research in Exercise Physiology (the Compendium has no pickleball entry)",
        hr_calories: true,
        load: 0.5,
        bests: false,
        segments: false,
        variants: NO_VARIANTS,
        fit: (64, 84),
        health_connect: "OTHER_WORKOUT",
        tcx: "Other",
        strava: &["pickleball"],
        aliases: &[],
    },
    SportDef {
        code: 34,
        key: "badminton",
        name: "Badminton",
        group: Group::TeamRacket,
        icon: "badminton",
        records: Records::Indoor,
        main: Main::Time,
        distance: Distance::Court,
        climb: false,
        downhill: false,
        auto_pause: false,
        jump_ms: 12.0,
        calories: Calories::Met { met: 5.5 },
        calorie_source: "Compendium 15030: badminton, social",
        hr_calories: true,
        load: 0.7,
        bests: false,
        segments: false,
        variants: NO_VARIANTS,
        fit: (64, 95),
        health_connect: "BADMINTON",
        tcx: "Other",
        strava: &["badminton"],
        aliases: &[],
    },
    SportDef {
        code: 35,
        key: "volleyball",
        name: "Volleyball",
        group: Group::TeamRacket,
        icon: "volleyball",
        records: Records::Indoor,
        main: Main::Time,
        distance: Distance::Court,
        climb: false,
        downhill: false,
        auto_pause: false,
        jump_ms: 12.0,
        calories: Calories::Met { met: 4.0 },
        calorie_source: "Compendium 15710: volleyball, general; beach 15725",
        hr_calories: true,
        load: 0.5,
        bests: false,
        segments: false,
        variants: &[
            v!("indoor", "Indoor", true, (75, 0)),
            v!("beach", "Beach", false, (75, 0), 8.0),
        ],
        fit: (75, 0),
        health_connect: "VOLLEYBALL",
        tcx: "Other",
        strava: &["volleyball"],
        aliases: &[],
    },
    SportDef {
        code: 36,
        key: "golf",
        name: "Golf",
        group: Group::TeamRacket,
        icon: "golf",
        records: Records::Gps,
        main: Main::Time,
        distance: Distance::Gps,
        climb: true,
        downhill: false,
        auto_pause: false,
        jump_ms: 4.0,
        calories: Calories::Met { met: 4.3 },
        calorie_source: "Compendium 15265: golf, walking and carrying clubs; with a cart 15290",
        hr_calories: true,
        load: 0.5,
        bests: false,
        segments: false,
        variants: &[
            v!("walking", "Walking", false, (25, 0)),
            v!("cart", "With a cart", false, (25, 0), 3.5),
        ],
        fit: (25, 0),
        health_connect: "GOLF",
        tcx: "Other",
        strava: &["golf"],
        aliases: &[],
    },
    SportDef {
        code: 37,
        key: "martial_arts",
        name: "Martial arts",
        group: Group::TeamRacket,
        icon: "martialArts",
        records: Records::Indoor,
        main: Main::Time,
        distance: Distance::None,
        climb: false,
        downhill: false,
        auto_pause: false,
        jump_ms: 30.0,
        calories: Calories::Met { met: 5.3 },
        calorie_source: "Compendium 15425: martial arts, practice",
        hr_calories: true,
        load: 0.7,
        bests: false,
        segments: false,
        variants: NO_VARIANTS,
        fit: (80, 0),
        health_connect: "MARTIAL_ARTS",
        tcx: "Other",
        strava: &[],
        aliases: &["mixed_martial_arts", "karate", "judo", "jiu-jitsu", "taekwondo", "kickboxing", "MMA"],
    },
    SportDef {
        code: 38,
        key: "boxing",
        name: "Boxing",
        group: Group::TeamRacket,
        icon: "boxing",
        records: Records::Indoor,
        main: Main::Time,
        distance: Distance::None,
        climb: false,
        downhill: false,
        auto_pause: false,
        jump_ms: 30.0,
        calories: Calories::Met { met: 5.8 },
        calorie_source: "Compendium 15110: boxing, punching bag",
        hr_calories: true,
        load: 0.7,
        bests: false,
        segments: false,
        variants: NO_VARIANTS,
        fit: (47, 0),
        health_connect: "BOXING",
        tcx: "Other",
        strava: &[],
        aliases: &["sparring", "punching bag"],
    },
    SportDef {
        code: 39,
        key: "vr",
        name: "VR workout",
        group: Group::Gym,
        icon: "vr",
        records: Records::Indoor,
        main: Main::Time,
        distance: Distance::None,
        climb: false,
        downhill: false,
        auto_pause: false,
        jump_ms: 30.0,
        calories: Calories::Met { met: 5.0 },
        calorie_source: "Compendium 22280: active video game, total body, moderate to vigorous (Beat Saber measured near this); by kind of game",
        hr_calories: false,
        load: 0.7,
        bests: false,
        segments: false,
        variants: &[
            v!("rhythm", "Rhythm game", true, (10, 58), 5.0),
            v!("fitness_app", "Boxing or fitness app", true, (10, 58), 8.3),
            v!("dance", "Dance or full-body game", true, (10, 58), 7.5),
            v!("light", "Light game", true, (10, 58), 4.0),
        ],
        fit: (10, 58),
        health_connect: "OTHER_WORKOUT",
        tcx: "Other",
        strava: &[],
        aliases: &["virtual reality", "vr", "beat saber", "supernatural", "fitxr", "exergame", "vr fitness"],
    },
];

impl SportDef {
    /// Whether the sport measures distance (GPS or a machine). Sports that do not (a gym, a
    /// court, yoga) count their whole unpaused time as moving time.
    pub fn measures_distance(&self) -> bool {
        matches!(self.distance, Distance::Gps | Distance::Machine)
    }
}

/// The row for a sport.
pub fn def(s: Sport) -> &'static SportDef {
    &SPORTS[s as usize]
}

/// The sport with this stable key ("run", "ski_alpine").
pub fn by_key(key: &str) -> Option<Sport> {
    SPORTS
        .iter()
        .position(|d| d.key == key)
        .and_then(|i| Sport::from_code(i as u16))
}

fn squash(s: &str) -> String {
    s.chars()
        .filter(|c| c.is_ascii_alphanumeric())
        .flat_map(|c| c.to_lowercase())
        .collect()
}

/// A sport from a word in a file or another app (GPX type, TCX sport, FIT sport name, Strava
/// type, our own key, a common name). Unknown words are `Other`.
pub fn from_word(word: &str) -> Sport {
    let w = squash(word);
    if w.is_empty() {
        return Sport::Other;
    }
    // Our own keys and names first, then other apps' words.
    for (i, d) in SPORTS.iter().enumerate() {
        if squash(d.key) == w || squash(d.name) == w {
            return Sport::from_code(i as u16).unwrap_or(Sport::Other);
        }
    }
    for (i, d) in SPORTS.iter().enumerate() {
        if d.aliases.iter().any(|a| squash(a) == w) || d.strava.iter().any(|a| *a == w) {
            return Sport::from_code(i as u16).unwrap_or(Sport::Other);
        }
    }
    Sport::Other
}

/// A sport (and its variant key) from FIT sport and sub-sport numbers.
pub fn from_fit(sport: u8, sub: u8) -> (Sport, Option<&'static str>) {
    // Indoor rowing is a sub-sport some devices file under rowing, others under fitness
    // equipment.
    if sub == 14 {
        return (Sport::IndoorRower, None);
    }
    // A variant that FIT tells apart from its sport (indoor rides, pool swims, treadmills).
    for (i, d) in SPORTS.iter().enumerate() {
        for v in d.variants {
            if v.fit == (sport, sub) && v.fit != d.fit {
                return (
                    Sport::from_code(i as u16).unwrap_or(Sport::Other),
                    Some(v.key),
                );
            }
        }
    }
    for (i, d) in SPORTS.iter().enumerate() {
        if d.fit == (sport, sub) {
            return (Sport::from_code(i as u16).unwrap_or(Sport::Other), None);
        }
    }
    for (i, d) in SPORTS.iter().enumerate() {
        if d.fit.0 == sport && sport != 0 && sport != 4 && sport != 10 && sport != 31 && sport != 64
        {
            return (Sport::from_code(i as u16).unwrap_or(Sport::Other), None);
        }
    }
    (Sport::Other, None)
}

/// The table as JSON for the app.
pub fn table_json() -> String {
    #[derive(serde::Serialize)]
    struct Row<'a> {
        #[serde(flatten)]
        def: &'a SportDef,
        group_name: &'static str,
    }
    let rows: Vec<Row> = SPORTS
        .iter()
        .map(|d| Row {
            def: d,
            group_name: d.group.name(),
        })
        .collect();
    serde_json::to_string(&rows).unwrap_or_else(|_| "[]".into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn numbers_match_positions_and_keys_are_unique() {
        for (i, d) in SPORTS.iter().enumerate() {
            assert_eq!(d.code as usize, i, "{}", d.key);
            assert_eq!(
                Sport::from_code(d.code).map(|s| s as u16),
                Some(d.code),
                "{}",
                d.key
            );
            assert_eq!(
                SPORTS.iter().filter(|e| e.key == d.key).count(),
                1,
                "{}",
                d.key
            );
            assert_eq!(
                SPORTS.iter().filter(|e| e.name == d.name).count(),
                1,
                "{}",
                d.name
            );
            assert_eq!(
                SPORTS.iter().filter(|e| e.icon == d.icon).count(),
                1,
                "icon {}",
                d.icon
            );
        }
        assert_eq!(SPORTS.len(), 40);
        assert_eq!(Sport::from_code(40), None);
    }

    /// The launch sports keep the numbers old activities and settings were saved with.
    #[test]
    fn launch_sports_keep_their_numbers() {
        let keys: Vec<&str> = SPORTS[..8].iter().map(|d| d.key).collect();
        assert_eq!(
            keys,
            ["run", "ride", "walk", "hike", "swim", "strength", "yoga", "other"]
        );
    }

    #[test]
    fn every_sport_states_its_honesty_rules() {
        for d in SPORTS {
            assert!(!d.calorie_source.is_empty(), "{}", d.key);
            assert!(d.jump_ms > 0.0 && d.jump_ms <= 45.0, "{}", d.key);
            assert!(d.load > 0.0 && d.load <= 1.0, "{}", d.key);
            assert!(!d.health_connect.is_empty(), "{}", d.key);
            assert!(["Running", "Biking", "Other"].contains(&d.tcx), "{}", d.key);
            match d.calories {
                Calories::Met { met } => assert!((1.0..=16.0).contains(&met), "{}", d.key),
                Calories::MetBySpeed { bands, top, indoor } => {
                    assert!(bands.windows(2).all(|w| w[0].0 < w[1].0), "{}", d.key);
                    assert!(top > 1.0 && indoor > 1.0, "{}", d.key);
                }
                _ => {}
            }
            // Distance only where it can be measured.
            if d.records == Records::Indoor {
                assert_ne!(d.distance, Distance::Gps, "{}", d.key);
            }
            // Location only where it measures something: no GPS for a court or a gym.
            if matches!(d.distance, Distance::Court | Distance::None) {
                assert_eq!(d.records, Records::Indoor, "{}", d.key);
            }
            if d.bests {
                assert_eq!(d.distance, Distance::Gps, "{}", d.key);
            }
            // Downhill sports show descent, never climb.
            if d.downhill {
                assert!(!d.climb && !d.auto_pause, "{}", d.key);
            }
            // Heart-rate calories are not used where the formula overstates.
            if matches!(
                d.key,
                "strength" | "yoga" | "pilates" | "climbing" | "bouldering" | "wheelchair" | "vr"
            ) {
                assert!(!d.hr_calories, "{}", d.key);
            }
        }
    }

    #[test]
    fn words_from_files_and_apps() {
        assert_eq!(from_word("running"), Sport::Run);
        assert_eq!(from_word("Trail Run"), Sport::Run);
        assert_eq!(from_word("AlpineSki"), Sport::SkiAlpine);
        assert_eq!(from_word("Stand Up Paddling"), Sport::Sup);
        assert_eq!(from_word("SUP"), Sport::Sup);
        assert_eq!(from_word("kayaking"), Sport::Kayak);
        assert_eq!(from_word("WeightTraining"), Sport::Strength);
        assert_eq!(from_word("ski_alpine"), Sport::SkiAlpine);
        assert_eq!(from_word("Downhill ski"), Sport::SkiAlpine);
        assert_eq!(from_word("Wheelchair"), Sport::Wheelchair);
        assert_eq!(from_word("Pickleball"), Sport::Pickleball);
        assert_eq!(from_word("curling"), Sport::Other);
        assert_eq!(from_word(""), Sport::Other);
    }

    #[test]
    fn fit_numbers_round_trip() {
        for d in SPORTS {
            let (s, _) = from_fit(d.fit.0, d.fit.1);
            assert_eq!(def(s).fit.0, d.fit.0, "{}", d.key);
        }
        assert_eq!(from_fit(15, 0).0, Sport::Rowing);
        assert_eq!(from_fit(4, 14).0, Sport::IndoorRower);
        assert_eq!(from_fit(2, 6), (Sport::Ride, Some("indoor")));
        assert_eq!(from_fit(5, 17), (Sport::Swim, Some("pool")));
        assert_eq!(from_fit(1, 1), (Sport::Run, Some("treadmill")));
        assert_eq!(from_fit(10, 20).0, Sport::Strength);
        assert_eq!(from_fit(31, 69).0, Sport::Bouldering);
        assert_eq!(from_fit(200, 0).0, Sport::Other);
    }

    fn dq(s: &str) -> String {
        let escaped = s
            .replace('\\', "\\\\")
            .replace('\'', "\\'")
            .replace('$', "\\$");
        format!("'{escaped}'")
    }

    fn snake<T: serde::Serialize>(v: &T) -> String {
        serde_json::to_value(v)
            .unwrap()
            .as_str()
            .unwrap()
            .to_string()
    }

    fn list(v: &[&str]) -> String {
        format!(
            "[{}]",
            v.iter().map(|x| dq(x)).collect::<Vec<_>>().join(", ")
        )
    }

    fn calories(c: &Calories) -> String {
        match c {
            Calories::Met { met } => format!("SportCalories.met({met:?})"),
            Calories::MetBySpeed { bands, top, indoor } => format!(
                "SportCalories.bySpeed([{}], top: {top:?}, indoor: {indoor:?})",
                bands
                    .iter()
                    .map(|(u, m)| format!("({u:?}, {m:?})"))
                    .collect::<Vec<_>>()
                    .join(", ")
            ),
            other => format!(
                "SportCalories.formula({})",
                dq(serde_json::to_value(other).unwrap()["kind"]
                    .as_str()
                    .unwrap())
            ),
        }
    }

    /// The app's copy of the table (`app/lib/sports_data.dart`), generated here so the two never
    /// drift apart.
    fn dart_table() -> String {
        let mut o = String::new();
        o.push_str(
            "// Generated from core/src/sports.rs by the core test `dart_table_is_current`\n",
        );
        o.push_str(
            "// (run it with WAYPOINT_WRITE_DART=1 to rewrite this file). Do not edit by hand.\n\n",
        );
        o.push_str("import 'sport_def.dart';\n\n");
        o.push_str("const sportDefs = <SportDef>[\n");
        for d in SPORTS {
            o.push_str("  SportDef(\n");
            o.push_str(&format!(
                "    code: {},\n    key: {},\n    name: {},\n",
                d.code,
                dq(d.key),
                dq(d.name)
            ));
            o.push_str(&format!(
                "    group: {},\n    groupName: {},\n",
                dq(&snake(&d.group)),
                dq(d.group.name())
            ));
            o.push_str(&format!(
                "    icon: {},\n    records: {},\n    main: {},\n    distance: {},\n",
                dq(d.icon),
                dq(&snake(&d.records)),
                dq(&snake(&d.main)),
                dq(&snake(&d.distance))
            ));
            o.push_str(&format!(
                "    climb: {},\n    downhill: {},\n    autoPause: {},\n    jumpMs: {:?},\n",
                d.climb, d.downhill, d.auto_pause, d.jump_ms
            ));
            o.push_str(&format!(
                "    calories: {},\n    calorieSource: {},\n    hrCalories: {},\n",
                calories(&d.calories),
                dq(d.calorie_source),
                d.hr_calories
            ));
            o.push_str(&format!(
                "    load: {:?},\n    bests: {},\n    segments: {},\n",
                d.load, d.bests, d.segments
            ));
            o.push_str("    variants: [");
            for v in d.variants {
                o.push_str(&format!(
                    "\n      SportVariant(key: {}, name: {}, indoor: {}{}),",
                    dq(v.key),
                    dq(v.name),
                    v.indoor,
                    v.met.map(|m| format!(", met: {m:?}")).unwrap_or_default()
                ));
            }
            o.push_str(if d.variants.is_empty() {
                "],\n"
            } else {
                "\n    ],\n"
            });
            o.push_str(&format!(
                "    healthConnect: {},\n    aliases: {},\n  ),\n",
                dq(d.health_connect),
                list(d.aliases)
            ));
        }
        o.push_str("];\n");
        o
    }

    /// The Health Connect map for the Android app (HealthSports.kt): every sport's exercise type
    /// by the table's name, both ways. Health Connect names compile against the library, so a
    /// wrong one fails the build rather than writing the wrong sport.
    fn kotlin_table() -> String {
        let mut o = String::new();
        o.push_str(
            "// Generated from core/src/sports.rs by the core test `kotlin_table_is_current`
",
        );
        o.push_str(
            "// (run it with WAYPOINT_WRITE_DART=1 to rewrite this file). Do not edit by hand.
",
        );
        o.push_str(
            "package org.waypoint.waypoint_app

",
        );
        o.push_str(
            "import androidx.health.connect.client.records.ExerciseSessionRecord as E

",
        );
        o.push_str(
            "object HealthSports {
",
        );
        o.push_str("    /** The Health Connect exercise type for a sport key (indoor and pool variants included). */
");
        o.push_str(
            "    fun typeOf(key: String, indoor: Boolean, hasRoute: Boolean): Int = when (key) {
",
        );
        o.push_str("        \"run\" -> if (indoor) E.EXERCISE_TYPE_RUNNING_TREADMILL else E.EXERCISE_TYPE_RUNNING
");
        o.push_str("        \"ride\" -> if (indoor) E.EXERCISE_TYPE_BIKING_STATIONARY else E.EXERCISE_TYPE_BIKING
");
        o.push_str("        \"swim\" -> if (hasRoute) E.EXERCISE_TYPE_SWIMMING_OPEN_WATER else E.EXERCISE_TYPE_SWIMMING_POOL
");
        for d in SPORTS {
            if matches!(d.key, "run" | "ride" | "swim") {
                continue;
            }
            o.push_str(&format!(
                "        \"{}\" -> E.EXERCISE_TYPE_{}
",
                d.key, d.health_connect
            ));
        }
        o.push_str(
            "        else -> E.EXERCISE_TYPE_OTHER_WORKOUT
    }

",
        );
        o.push_str("    /** The sport key for a Health Connect exercise type; the first sport in the table wins. */
");
        o.push_str(
            "    fun keyOf(type: Int): String = when (type) {
",
        );
        o.push_str(
            "        E.EXERCISE_TYPE_RUNNING_TREADMILL -> \"run\"
",
        );
        o.push_str(
            "        E.EXERCISE_TYPE_BIKING_STATIONARY -> \"ride\"
",
        );
        o.push_str(
            "        E.EXERCISE_TYPE_SWIMMING_POOL -> \"swim\"
",
        );
        o.push_str(
            "        E.EXERCISE_TYPE_WEIGHTLIFTING -> \"strength\"
",
        );
        let mut seen: Vec<&str> = vec!["OTHER_WORKOUT"];
        for d in SPORTS {
            if seen.contains(&d.health_connect) {
                continue;
            }
            seen.push(d.health_connect);
            o.push_str(&format!(
                "        E.EXERCISE_TYPE_{} -> \"{}\"
",
                d.health_connect, d.key
            ));
        }
        o.push_str(
            "        else -> \"other\"
    }

",
        );
        o.push_str(
            "    /** The sport's name, for an imported workout's title (\"Rowing from Garmin\"). */
",
        );
        o.push_str(
            "    fun nameOf(key: String): String = when (key) {
",
        );
        for d in SPORTS {
            o.push_str(&format!(
                "        \"{}\" -> \"{}\"
",
                d.key, d.name
            ));
        }
        o.push_str(
            "        else -> \"Workout\"
    }

",
        );
        o.push_str(
            "    /** Indoors by its type (no route expected). */
",
        );
        o.push_str(
            "    fun indoor(type: Int): Boolean = type == E.EXERCISE_TYPE_RUNNING_TREADMILL ||
",
        );
        o.push_str(
            "        type == E.EXERCISE_TYPE_BIKING_STATIONARY ||
",
        );
        o.push_str(
            "        type == E.EXERCISE_TYPE_SWIMMING_POOL ||
",
        );
        o.push_str(
            "        type == E.EXERCISE_TYPE_ROWING_MACHINE ||
",
        );
        o.push_str(
            "        type == E.EXERCISE_TYPE_ELLIPTICAL ||
",
        );
        o.push_str(
            "        type == E.EXERCISE_TYPE_STAIR_CLIMBING_MACHINE
}
",
        );
        o
    }

    #[test]
    fn kotlin_table_is_current() {
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../app/android/app/src/main/kotlin/org/waypoint/waypoint_app/HealthSports.kt");
        let want = kotlin_table();
        if std::env::var("WAYPOINT_WRITE_DART").is_ok() {
            std::fs::write(&path, &want).unwrap();
        }
        let have = std::fs::read_to_string(&path).unwrap_or_default();
        assert!(
            have.replace("\r\n", "\n") == want,
            "HealthSports.kt is out of date: run this test with WAYPOINT_WRITE_DART=1"
        );
    }

    #[test]
    fn dart_table_is_current() {
        let path =
            std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../app/lib/sports_data.dart");
        let want = dart_table();
        if std::env::var("WAYPOINT_WRITE_DART").is_ok() {
            std::fs::write(&path, &want).unwrap();
        }
        // Layout does not matter (the Dart formatter may re-wrap the file), only the content:
        // compared without whitespace or trailing commas.
        let squeeze = |t: &str| {
            t.chars()
                .filter(|c| !c.is_whitespace())
                .collect::<String>()
                .replace(",)", ")")
                .replace(",]", "]")
        };
        let have = std::fs::read_to_string(&path).unwrap_or_default();
        assert!(
            squeeze(&have) == squeeze(&want),
            "app/lib/sports_data.dart is out of date: run this test with WAYPOINT_WRITE_DART=1"
        );
    }

    #[test]
    fn table_json_lists_every_sport() {
        let v: serde_json::Value = serde_json::from_str(&table_json()).unwrap();
        let rows = v.as_array().unwrap();
        assert_eq!(rows.len(), SPORTS.len());
        assert_eq!(rows[15]["key"], "ski_alpine");
        assert_eq!(rows[15]["group_name"], "Snow and ice");
        assert_eq!(rows[8]["calories"]["kind"], "met_by_speed");
    }
}
