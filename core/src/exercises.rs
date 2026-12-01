//! The exercise library (Stage 5, plan section 6): about 200 exercises written for Waypoint and
//! released as CC0 (core/data/exercises.json; docs/dependencies.md). Built into the app, so it
//! works offline and nothing about what you lift is ever looked up anywhere.

use std::sync::OnceLock;

use serde::{Deserialize, Serialize};

pub const MUSCLES: [&str; 18] = [
    "chest",
    "upper_back",
    "lats",
    "lower_back",
    "front_shoulders",
    "side_shoulders",
    "rear_shoulders",
    "biceps",
    "triceps",
    "forearms",
    "abs",
    "obliques",
    "glutes",
    "quads",
    "hamstrings",
    "inner_thighs",
    "outer_hips",
    "calves",
];

pub const EQUIPMENT: [&str; 14] = [
    "barbell",
    "dumbbell",
    "kettlebell",
    "machine",
    "cable",
    "bodyweight",
    "band",
    "smith_machine",
    "ez_bar",
    "trap_bar",
    "bench",
    "pull_up_bar",
    "medicine_ball",
    "other",
];

pub const CATEGORIES: [&str; 10] = [
    "chest",
    "back",
    "shoulders",
    "arms",
    "legs",
    "core",
    "full_body",
    "conditioning",
    "bodyweight",
    "mobility",
];

/// What a set of the exercise holds.
pub const KINDS: [&str; 5] = [
    "weight_reps",
    "reps",
    "time",
    "weight_time",
    "distance_time",
];

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Exercise {
    pub id: String,
    pub name: String,
    pub aliases: Vec<String>,
    pub category: String,
    pub kind: String,
    pub primary: Vec<String>,
    pub secondary: Vec<String>,
    pub equipment: String,
    pub unilateral: bool,
    pub rest_s: u32,
    pub how: Vec<String>,
}

const SOURCE: &str = include_str!("../data/exercises.json");

/// Every exercise, in the file's order (by category, then name).
pub fn library() -> &'static [Exercise] {
    static LIB: OnceLock<Vec<Exercise>> = OnceLock::new();
    LIB.get_or_init(|| serde_json::from_str(SOURCE).unwrap_or_default())
}

pub fn by_id(id: &str) -> Option<&'static Exercise> {
    library().iter().find(|e| e.id == id)
}

/// The library as JSON for the app.
pub fn library_json() -> &'static str {
    SOURCE
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashSet;

    #[test]
    fn the_library_reads_and_is_the_right_size() {
        let lib: Vec<Exercise> = serde_json::from_str(SOURCE).expect("exercises.json reads");
        assert!((190..=230).contains(&lib.len()), "{}", lib.len());
        assert_eq!(library().len(), lib.len());
    }

    #[test]
    fn every_entry_is_well_formed() {
        let mut ids = HashSet::new();
        let mut names = HashSet::new();
        for e in library() {
            assert!(ids.insert(e.id.as_str()), "duplicate id {}", e.id);
            assert!(
                names.insert(e.name.to_lowercase()),
                "duplicate name {}",
                e.name
            );
            assert!(
                e.id.chars()
                    .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '_'),
                "{}",
                e.id
            );
            assert!(
                !e.id.starts_with("own:"),
                "own: is for people's own exercises"
            );
            assert!(CATEGORIES.contains(&e.category.as_str()), "{}", e.id);
            assert!(KINDS.contains(&e.kind.as_str()), "{}", e.id);
            assert!(EQUIPMENT.contains(&e.equipment.as_str()), "{}", e.id);
            assert!((1..=3).contains(&e.primary.len()), "{}", e.id);
            assert!(e.secondary.len() <= 4, "{}", e.id);
            for m in e.primary.iter().chain(&e.secondary) {
                assert!(MUSCLES.contains(&m.as_str()), "{}: {m}", e.id);
            }
            assert!(
                e.primary.iter().all(|m| !e.secondary.contains(m)),
                "{}",
                e.id
            );
            assert!((2..=4).contains(&e.how.len()), "{}", e.id);
            assert!(
                e.how.iter().all(|l| !l.trim().is_empty() && l.len() <= 140),
                "{}",
                e.id
            );
            assert!(
                [30, 60, 90, 120, 180].contains(&e.rest_s),
                "{}: {}",
                e.id,
                e.rest_s
            );
        }
    }

    #[test]
    fn the_staples_are_there() {
        for id in [
            "barbell_bench_press",
            "barbell_back_squat",
            "barbell_deadlift",
            "pull_up",
            "push_up",
            "plank",
        ] {
            assert!(by_id(id).is_some(), "{id}");
        }
    }
}
