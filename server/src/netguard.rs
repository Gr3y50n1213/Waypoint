//! Which addresses a secret or a signed request may go to in the clear: only this very machine.

/// Whether `url` is plain http to this machine (for tests and a stand-in). The host is read from
/// the address itself: anything with a user name in it, such as `http://localhost:80@evil.example`,
/// is refused.
pub(crate) fn is_loopback_http(url: &str) -> bool {
    let Some(rest) = url.strip_prefix("http://") else {
        return false;
    };
    let authority = rest.split(['/', '?', '#']).next().unwrap_or("");
    if authority.contains('@') {
        return false;
    }
    let host = match authority.rsplit_once(':') {
        Some((h, port)) if !port.is_empty() && port.bytes().all(|b| b.is_ascii_digit()) => h,
        _ => authority,
    };
    host == "127.0.0.1" || host == "localhost"
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_this_machine_counts_and_no_user_name_can_hide_another_host() {
        for fine in [
            "http://127.0.0.1:8080/x",
            "http://localhost/x",
            "http://localhost:9",
        ] {
            assert!(is_loopback_http(fine), "{fine}");
        }
        for sneaky in [
            "https://127.0.0.1",
            "http://localhost:80@evil.example/x",
            "http://127.0.0.1:1@evil.example",
            "http://user@127.0.0.1/x",
            "http://localhost.evil.example/x",
            "http://127.0.0.1.evil.example",
            "http://127.0.0.1:/x",
            "http://127.0.0.1:80x/x",
        ] {
            assert!(!is_loopback_http(sneaky), "{sneaky}");
        }
    }
}
