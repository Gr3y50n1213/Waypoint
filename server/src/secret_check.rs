//! Refuses weak secrets given to the server from outside (AGENT-GUARDRAILS 4.1): the push relay
//! token and the off-site backup key. The server's own secrets are made at random on first run
//! and never pass through here. An example value left unchanged, a common word or a repetitive
//! string stops the server or the relay with a plain reason, instead of running with it.

/// Words that mark an example or a guessable value, compared without case.
const WEAK_WORDS: &[&str] = &[
    "changeme",
    "change-me",
    "change_me",
    "password",
    "passw0rd",
    "secret",
    "example",
    "placeholder",
    "your",
    "replace",
    "default",
    "letmein",
    "qwerty",
    "123456",
    "abcdef",
    "xxxx",
    "todo",
];

/// Fewer distinct characters than this is a typed pattern, not a random value (random hex of
/// 64 characters has 16, random base64 of 32 has about 25).
const MIN_DISTINCT: usize = 10;

/// Why `secret` is too weak to use, or None. `min_chars` is the shortest accepted length.
pub fn weakness(secret: &str, min_chars: usize) -> Option<String> {
    let s = secret.trim();
    if s.chars().count() < min_chars {
        return Some(format!("it must be at least {min_chars} characters"));
    }
    let lower = s.to_lowercase();
    // A key of 64 hex characters (what `offsite key` and `openssl rand -hex 32` make) is not
    // searched for words: random hex holds "abcdef" or "123456" now and then, and refusing an
    // existing backup key would lock its copies away (review of 2026-11-25, server #12). Its
    // other checks still apply.
    let random_hex = s.len() == 64 && s.bytes().all(|b| b.is_ascii_hexdigit());
    if let Some(w) = WEAK_WORDS
        .iter()
        .find(|w| !random_hex && lower.contains(*w))
    {
        return Some(format!(
            "it contains \"{w}\"; use a random value (openssl rand -hex 32)"
        ));
    }
    let mut distinct: Vec<char> = lower.chars().collect();
    distinct.sort_unstable();
    distinct.dedup();
    if distinct.len() < MIN_DISTINCT {
        return Some("it repeats too few characters; use a random value".into());
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn examples_common_words_and_patterns_are_refused() {
        for weak in [
            "",
            "short",
            "changemechangemechangemechangeme",
            "supersecretkeysupersecretkeysupersecretkey",
            "my-password-for-the-push-relay-2026",
            "REPLACE_WITH_A_LONG_RANDOM_VALUE_PLEASE",
            "<your relay token, at least 32 characters>",
            "00000000000000000000000000000000",
            "abababababababababababababababababab",
            "0000000000000000000000000000000000000000000000000000000000000000",
        ] {
            assert!(weakness(weak, 32).is_some(), "{weak:?} is refused");
        }
    }

    #[test]
    fn a_random_hex_key_that_happens_to_hold_a_word_still_passes() {
        let random = "9f86d081884c7d659a2fabcdef5ad015a3bf4f1b2b0b822cd15d6c15b0f00a08";
        assert_eq!(weakness(random, 64), None);
        assert!(
            weakness(&"0".repeat(64), 64).is_some(),
            "but not a repeated one"
        );
    }

    #[test]
    fn random_values_pass() {
        // A key made the way `waypoint-server offsite key` makes one.
        let made = crate::offsite::new_key().unwrap();
        assert_eq!(weakness(&made, 64), None);
        for good in [
            "kq7RZt2mWx9vLp4NcY8hJd3bFs6GaE1u",
            "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08",
        ] {
            assert_eq!(weakness(good, 32), None, "{good}");
        }
    }
}

#[cfg(test)]
mod start_tests {
    #[test]
    fn the_server_will_not_start_with_an_example_relay_token() {
        let dir = std::env::temp_dir().join(format!("waypoint-weak-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let mut config = crate::Config::for_tests(dir.clone());
        config.push_relay_token = Some("changemechangemechangemechangeme".into());
        let err = crate::AppState::open(config).err().expect("refused");
        assert!(
            err.to_string().contains("WAYPOINT_PUSH_RELAY_TOKEN"),
            "{err}"
        );
        let mut config = crate::Config::for_tests(dir.clone());
        config.push_relay_token = Some("kq7RZt2mWx9vLp4NcY8hJd3bFs6GaE1u".into());
        assert!(crate::AppState::open(config).is_ok());
        let _ = std::fs::remove_dir_all(&dir);
    }
}
