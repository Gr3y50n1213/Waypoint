//! The client for NCMEC's CyberTipline Reporting API (ADR 0029 and 0034,
//! docs/adr/0034-automatic-reports-to-ncmec.md). Built from NCMEC's public documentation
//! (https://report.cybertip.org/ispws/documentation); its schema file needs a login, so the XML
//! here follows the documented element order and has not yet been checked against the schema or
//! NCMEC's test server. The first step after registration is `waypoint-server cybertip check`
//! against `https://exttest.cybertip.org/ispws`.
//!
//! Off unless `WAYPOINT_NCMEC_URL` is set. The flow for one case is open (`open_report`,
//! `/submit`), upload each file (`upload_files`: `/upload`, `/fileinfo`), finish (`finish`,
//! `/finish`). The steps are separate calls so that the caller (`cybertip_cases`) writes down in
//! the database what it is about to do before it does it: after a crash an open report is
//! retracted, and a report whose finish may have gone through is only ever finished again, never
//! opened anew ("already finished" counts as done). That is what keeps a case to one report.
//!
//! Nothing here reads what it sends: the material arrives as bytes, and nobody at the provider
//! looks at it. No error text carries content; only a code and a fixed phrase are kept.

use crate::maps::civil;
use zeroize::Zeroizing;

/// The incident type for child sexual abuse material.
const INCIDENT_TYPE: &str = "Child Pornography (possession, manufacture, and distribution)";
/// What every report says about how it was made. No item content is ever put in text.
const AUTOMATIC: &str = "Sent automatically by the service's software after independent \
members reported this item and it was held. No person at the provider has viewed the reported \
material. The provider keeps no IP addresses.";
const LOCKED: &str = " Some of the material is end-to-end encrypted: the provider holds only \
the encrypted bytes and cannot open them.";
const SCHEMA: &str = "https://report.cybertip.org/ispws/xsd";
/// The most files one report carries, the biggest one, and all of them together (they are held in
/// memory while the report is made); more are left out and counted in the report.
pub const MAX_FILES: usize = 20;
pub const MAX_FILE_BYTES: usize = 64 << 20;
pub const MAX_TOTAL_BYTES: usize = 128 << 20;

/// The operator's connection to NCMEC. Its password is never shown (no `Debug`).
pub struct Settings {
    base: String,
    user: String,
    password: Zeroizing<String>,
    contact: Contact,
    legal_url: Option<String>,
}

struct Contact {
    first: String,
    last: String,
    email: String,
}

impl Settings {
    /// Reads `WAYPOINT_NCMEC_*`. `Ok(None)` when sending is off; `Err` (a plain reason) when it
    /// is half set up, so the server refuses to guess.
    pub fn from_env() -> Result<Option<Settings>, String> {
        Self::from_lookup(|k| std::env::var(k).ok(), |p| std::fs::read_to_string(p))
    }

    pub fn from_lookup(
        get: impl Fn(&str) -> Option<String>,
        read: impl Fn(&str) -> std::io::Result<String>,
    ) -> Result<Option<Settings>, String> {
        let val = |k: &str| get(k).map(|v| v.trim().to_string()).unwrap_or_default();
        let base = val("WAYPOINT_NCMEC_URL");
        if base.is_empty() {
            return Ok(None);
        }
        let base = base.trim_end_matches('/').to_string();
        if !(base.starts_with("https://") || is_loopback_http(&base)) {
            return Err("WAYPOINT_NCMEC_URL must be an https address".into());
        }
        let user = val("WAYPOINT_NCMEC_USER");
        if user.is_empty() || user.len() > 100 {
            return Err("WAYPOINT_NCMEC_USER is missing or too long".into());
        }
        let file = val("WAYPOINT_NCMEC_PASSWORD_FILE");
        if file.is_empty() {
            return Err("WAYPOINT_NCMEC_PASSWORD_FILE is not set".into());
        }
        let raw = Zeroizing::new(
            read(&file).map_err(|_| "WAYPOINT_NCMEC_PASSWORD_FILE cannot be read".to_string())?,
        );
        let password = raw.trim_end_matches(['\r', '\n']).to_string();
        if let Some(why) = weak_password(&password) {
            return Err(format!("the NCMEC password {why}"));
        }
        let email = val("WAYPOINT_NCMEC_CONTACT_EMAIL");
        let plausible = email.len() <= 254
            && email.contains('@')
            && !email
                .contains(|c: char| c.is_whitespace() || c.is_control() || "<>&\"'".contains(c));
        if !plausible {
            return Err("WAYPOINT_NCMEC_CONTACT_EMAIL is missing or not an email address".into());
        }
        let (first, last) = (
            val("WAYPOINT_NCMEC_CONTACT_FIRST"),
            val("WAYPOINT_NCMEC_CONTACT_LAST"),
        );
        if first.len() > 100 || last.len() > 100 {
            return Err("the contact names are too long".into());
        }
        let legal_url = Some(val("WAYPOINT_NCMEC_LEGAL_URL")).filter(|u| !u.is_empty());
        if legal_url
            .as_ref()
            .is_some_and(|u| !u.starts_with("https://") || u.len() > 2083)
        {
            return Err("WAYPOINT_NCMEC_LEGAL_URL must be an https address".into());
        }
        Ok(Some(Settings {
            base,
            user,
            password: Zeroizing::new(password),
            contact: Contact { first, last, email },
            legal_url,
        }))
    }
}

/// Whether `url` is plain http to this very machine (a test stand-in). The host is read from the
/// address itself: anything with a user name in it, such as `http://localhost:80@evil.example`,
/// is refused, so the login cannot go in the clear to another host.
fn is_loopback_http(url: &str) -> bool {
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

/// The password is NCMEC's own, not ours to strengthen; only an empty or documentation value is
/// refused.
fn weak_password(p: &str) -> Option<&'static str> {
    let lower = p.to_lowercase();
    if p.len() < 8 {
        Some("is shorter than 8 characters")
    } else if ["pswd123", "changeme", "placeholder", "example"]
        .iter()
        .any(|w| lower.contains(w))
    {
        Some("looks like an example value")
    } else {
        None
    }
}

/// What is reported, as bytes only: gathered by `cybertip_cases`, never read here.
pub struct Material {
    /// "post", "comment" or "profile", and the item's id.
    pub kind: String,
    pub item_id: String,
    /// When the item was made, for the incident time.
    pub incident_ms: i64,
    /// The poster's account number and username, when still known.
    pub account_id: Option<String>,
    pub username: Option<String>,
    /// Whether the item was public (anyone could read it).
    pub public: bool,
    pub files: Vec<MaterialFile>,
    /// Files left out because of the limits.
    pub left_out: usize,
}

pub struct MaterialFile {
    /// A name this software gave it (the original name is not kept).
    pub name: String,
    pub bytes: Vec<u8>,
    /// Whether the bytes are the readable file (false: sealed bytes the provider cannot open).
    pub readable: bool,
    pub stored_ms: i64,
}

/// Why a send did not complete, and what to do about it.
#[derive(Debug, PartialEq)]
pub enum Failure {
    /// Try again later: no answer, a server error, a limit.
    Retry(String),
    /// The login or its permission was refused: nothing can be sent until the operator fixes it.
    Credentials(String),
    /// NCMEC rejected the report itself; the same text will be rejected again.
    Rejected(String),
    /// The open report is gone (retracted or expired): start the whole case again.
    Restart,
}

/// An answer from the service: its code and the ids it gave back.
#[derive(Debug, PartialEq)]
struct Reply {
    code: i64,
    report_id: Option<i64>,
    file_id: Option<String>,
}

/// The documented codes, as fixed phrases (the service's own text is never kept).
fn phrase(code: i64) -> &'static str {
    match code {
        1000 => "server error",
        1100 | 1300 => "save failed",
        1110 | 1111 => "upload failed",
        1210 => "resource not found",
        2000 => "authentication required",
        3000 => "not authorized",
        3100 => "not authorized to submit",
        3300 => "not authorized to update",
        4000 => "invalid request",
        4100 => "validation failed",
        4110 => "malformed XML",
        4200 => "malformed file",
        5001 => "report does not exist",
        5002 => "file does not exist",
        5101 => "report already retracted",
        5102 => "report already finished",
        _ => "refused",
    }
}

fn classify(code: i64) -> Failure {
    let why = format!("NCMEC answered {code} ({})", phrase(code));
    match code {
        2000 | 3000 | 3100 | 3300 => Failure::Credentials(why),
        4000 | 4100 | 4110 | 4200 | 5002 => Failure::Rejected(why),
        _ => Failure::Retry(why),
    }
}

/// The text between `<name>` and `</name>`, first occurrence, trimmed.
fn tag<'a>(xml: &'a str, name: &str) -> Option<&'a str> {
    let open = format!("<{name}>");
    let start = xml.find(&open)? + open.len();
    let end = xml[start..].find(&format!("</{name}>"))? + start;
    Some(xml[start..end].trim())
}

fn parse_reply(xml: &str) -> Option<Reply> {
    Some(Reply {
        code: tag(xml, "responseCode")?.parse().ok()?,
        report_id: tag(xml, "reportId").and_then(|v| v.parse().ok()),
        file_id: tag(xml, "fileId")
            .filter(|v| v.len() <= 128 && v.bytes().all(|b| b.is_ascii_alphanumeric()))
            .map(str::to_string),
    })
}

/// `s` as XML text: invalid characters dropped, the five markup characters escaped, cut to `max`
/// characters.
fn esc(s: &str, max: usize) -> String {
    let mut out = String::new();
    for c in s
        .chars()
        .filter(|c| {
            matches!(c, '\t' | '\n' | '\r') || (*c >= ' ' && *c != '\u{fffe}' && *c != '\u{ffff}')
        })
        .take(max)
    {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&apos;"),
            c => out.push(c),
        }
    }
    out
}

/// A UTC time as ISO 8601 with a zone, as the service wants.
fn iso(ms: i64) -> String {
    let secs = ms.div_euclid(1000);
    let (y, m, d) = civil(secs.div_euclid(86_400));
    let t = secs.rem_euclid(86_400);
    format!(
        "{y:04}-{m:02}-{d:02}T{:02}:{:02}:{:02}Z",
        t / 3600,
        t % 3600 / 60,
        t % 60
    )
}

fn report_xml(s: &Settings, m: &Material, now_ms: i64) -> String {
    // The incident must lie in the past.
    let when = if m.incident_ms > 0 {
        m.incident_ms.min(now_ms - 1000)
    } else {
        now_ms - 1000
    };
    let mut note = AUTOMATIC.to_string();
    if m.files.iter().any(|f| !f.readable) {
        note.push_str(LOCKED);
    }
    if m.left_out > 0 {
        note.push_str(&format!(
            " {} more files were left out because of size limits.",
            m.left_out
        ));
    }
    let mut x = format!(
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<report xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\" xsi:noNamespaceSchemaLocation=\"{SCHEMA}\">\n"
    );
    x.push_str(&format!(
        "<incidentSummary><incidentType>{INCIDENT_TYPE}</incidentType><platform>Waypoint</platform><incidentDateTime>{}</incidentDateTime></incidentSummary>\n",
        iso(when)
    ));
    x.push_str(&format!(
        "<internetDetails><webPageIncident><additionalInfo>{}</additionalInfo></webPageIncident></internetDetails>\n",
        esc(&format!("A {} on the Waypoint service, item {}.", m.kind, m.item_id), 500)
    ));
    x.push_str("<reporter><reportingPerson>");
    for (el, v) in [
        ("firstName", &s.contact.first),
        ("lastName", &s.contact.last),
    ] {
        if !v.is_empty() {
            x.push_str(&format!("<{el}>{}</{el}>", esc(v, 100)));
        }
    }
    x.push_str(&format!(
        "<email>{}</email></reportingPerson>",
        esc(&s.contact.email, 254)
    ));
    x.push_str(&format!(
        "<companyTemplate>{}</companyTemplate>",
        esc(
            "Waypoint is end-to-end encrypted. Legal process: write to the contact address.",
            1000
        )
    ));
    if let Some(u) = &s.legal_url {
        x.push_str(&format!("<legalURL>{}</legalURL>", esc(u, 2083)));
    }
    x.push_str("</reporter>\n");
    if m.account_id.is_some() || m.username.is_some() {
        x.push_str("<personOrUserReported>");
        if let Some(id) = &m.account_id {
            x.push_str(&format!("<espIdentifier>{}</espIdentifier>", esc(id, 255)));
        }
        x.push_str("<espService>Waypoint</espService>");
        if let Some(u) = &m.username {
            x.push_str(&format!("<screenName>{}</screenName>", esc(u, 256)));
        }
        x.push_str("</personOrUserReported>\n");
    }
    x.push_str(&format!(
        "<additionalInfo>{}</additionalInfo>\n</report>\n",
        esc(&note, 3000)
    ));
    x
}

fn file_xml(report: i64, file_id: &str, m: &Material, f: &MaterialFile) -> String {
    let mut x = format!(
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<fileDetails xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\" xsi:noNamespaceSchemaLocation=\"{SCHEMA}\">\n<reportId>{report}</reportId><fileId>{}</fileId><originalFileName>{}</originalFileName>",
        esc(file_id, 128),
        esc(&f.name, 200)
    );
    if f.stored_ms > 0 {
        x.push_str(&format!(
            "<uploadedToEspTimestamp>{}</uploadedToEspTimestamp>",
            iso(f.stored_ms)
        ));
    }
    x.push_str(&format!(
        "<fileViewedByEsp>false</fileViewedByEsp><publiclyAvailable>{}</publiclyAvailable>",
        m.public && f.readable
    ));
    let info = if f.readable {
        "Stored as posted."
    } else {
        "End-to-end encrypted: the provider cannot open this file."
    };
    x.push_str(&format!(
        "<additionalInfo>{info}</additionalInfo>\n</fileDetails>\n"
    ));
    x
}

/// A `multipart/form-data` body: text fields, and optionally one file.
fn multipart(boundary: &str, fields: &[(&str, &str)], file: Option<(&str, &[u8])>) -> Vec<u8> {
    let mut b = Vec::new();
    for (name, value) in fields {
        b.extend_from_slice(format!("--{boundary}\r\nContent-Disposition: form-data; name=\"{name}\"\r\n\r\n{value}\r\n").as_bytes());
    }
    if let Some((filename, bytes)) = file {
        let safe: String = filename
            .chars()
            .map(|c| {
                if c.is_ascii_alphanumeric() || "._-".contains(c) {
                    c
                } else {
                    '_'
                }
            })
            .take(80)
            .collect();
        b.extend_from_slice(format!("--{boundary}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"{safe}\"\r\nContent-Type: application/octet-stream\r\n\r\n").as_bytes());
        b.extend_from_slice(bytes);
        b.extend_from_slice(b"\r\n");
    }
    b.extend_from_slice(format!("--{boundary}--\r\n").as_bytes());
    b
}

/// The connection to the service.
pub struct Client {
    http: reqwest::Client,
    base: String,
    user: String,
    password: Zeroizing<String>,
}

impl Client {
    pub fn new(s: &Settings) -> Result<Client, String> {
        let http = reqwest::Client::builder()
            .connect_timeout(std::time::Duration::from_secs(15))
            .timeout(std::time::Duration::from_secs(900))
            // A redirect could carry the login to another address.
            .redirect(reqwest::redirect::Policy::none())
            .https_only(!is_loopback_http(&s.base))
            .user_agent(concat!("waypoint-server/", env!("CARGO_PKG_VERSION")))
            .build()
            .map_err(|e| format!("cannot start the NCMEC client: {e}"))?;
        Ok(Client {
            http,
            base: s.base.clone(),
            user: s.user.clone(),
            password: s.password.clone(),
        })
    }

    async fn call(&self, path: &str, post: Option<(String, Vec<u8>)>) -> Result<Reply, Failure> {
        let url = format!("{}/{path}", self.base);
        let req = match post {
            Some((content_type, body)) => self
                .http
                .post(url)
                .header("Content-Type", content_type)
                .body(body),
            None => self.http.get(url),
        }
        .basic_auth(&self.user, Some(self.password.as_str()));
        let resp = req.send().await.map_err(|e| {
            Failure::Retry(format!(
                "no answer from NCMEC ({})",
                if e.is_timeout() {
                    "timeout"
                } else {
                    "connection"
                }
            ))
        })?;
        let status = resp.status();
        if status == reqwest::StatusCode::UNAUTHORIZED || status == reqwest::StatusCode::FORBIDDEN {
            return Err(Failure::Credentials(format!(
                "NCMEC refused the login (HTTP {})",
                status.as_u16()
            )));
        }
        const MAX_ANSWER: usize = 1 << 20;
        if resp.content_length().is_some_and(|n| n > MAX_ANSWER as u64) {
            return Err(Failure::Retry("the answer was too large".into()));
        }
        let mut resp = resp;
        let mut body = Vec::new();
        while let Some(chunk) = resp
            .chunk()
            .await
            .map_err(|_| Failure::Retry("the answer was cut off".into()))?
        {
            if body.len() + chunk.len() > MAX_ANSWER {
                return Err(Failure::Retry("the answer was too large".into()));
            }
            body.extend_from_slice(&chunk);
        }
        let text = String::from_utf8_lossy(&body);
        match parse_reply(&text) {
            Some(r) => Ok(r),
            None if status.is_server_error() => Err(Failure::Retry(format!(
                "NCMEC server error (HTTP {})",
                status.as_u16()
            ))),
            None => Err(Failure::Retry(format!(
                "an answer that is not a report answer (HTTP {})",
                status.as_u16()
            ))),
        }
    }

    async fn form(
        &self,
        path: &str,
        fields: &[(&str, &str)],
        file: Option<(&str, &[u8])>,
    ) -> Result<Reply, Failure> {
        let mut raw = [0u8; 16];
        getrandom::fill(&mut raw).map_err(|_| Failure::Retry("no randomness".into()))?;
        let boundary: String = raw.iter().map(|b| format!("{b:02x}")).collect();
        let body = multipart(&format!("wp{boundary}"), fields, file);
        self.call(
            path,
            Some((format!("multipart/form-data; boundary=wp{boundary}"), body)),
        )
        .await
    }

    fn ok(r: Reply) -> Result<Reply, Failure> {
        if r.code == 0 {
            Ok(r)
        } else {
            Err(classify(r.code))
        }
    }

    /// Whether the login works (`GET /status`).
    pub async fn status(&self) -> Result<(), Failure> {
        Self::ok(self.call("status", None).await?).map(|_| ())
    }

    /// Opens a report (`/submit`). Returns NCMEC's report number. Nothing is uploaded yet, and an
    /// open report that is never finished is deleted by NCMEC after an hour.
    pub async fn open_report(
        &self,
        s: &Settings,
        m: &Material,
        now_ms: i64,
    ) -> Result<i64, Failure> {
        let xml = report_xml(s, m, now_ms);
        let opened = Self::ok(
            self.call(
                "submit",
                Some(("text/xml; charset=utf-8".into(), xml.into_bytes())),
            )
            .await?,
        )?;
        opened
            .report_id
            .ok_or_else(|| Failure::Retry("an answer without a report number".into()))
    }

    /// Uploads each file of `m` to the open report, with its details.
    pub async fn upload_files(&self, report: i64, m: &Material) -> Result<(), Failure> {
        let id = report.to_string();
        for f in &m.files {
            let up = Self::ok(
                self.form("upload", &[("id", &id)], Some((&f.name, &f.bytes)))
                    .await?,
            )?;
            let file_id = up
                .file_id
                .ok_or_else(|| Failure::Retry("an upload answer without a file id".into()))?;
            let details = file_xml(report, &file_id, m, f);
            Self::ok(
                self.call(
                    "fileinfo",
                    Some(("text/xml; charset=utf-8".into(), details.into_bytes())),
                )
                .await?,
            )?;
        }
        Ok(())
    }

    /// Finishes an open report. "Already finished" is success (an earlier finish got through).
    pub async fn finish(&self, report: i64) -> Result<(), Failure> {
        let r = self
            .form("finish", &[("id", &report.to_string())], None)
            .await?;
        match r.code {
            0 | 5102 => Ok(()),
            5001 | 5101 => Err(Failure::Restart),
            c => Err(classify(c)),
        }
    }

    /// Cancels an open report. Not possible once it is finished.
    pub async fn retract(&self, report: i64) -> Result<(), Failure> {
        Self::ok(
            self.form("retract", &[("id", &report.to_string())], None)
                .await?,
        )
        .map(|_| ())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashMap;

    fn env(pairs: &[(&str, &str)]) -> impl Fn(&str) -> Option<String> {
        let m: HashMap<String, String> = pairs
            .iter()
            .map(|(k, v)| (k.to_string(), v.to_string()))
            .collect();
        move |k| m.get(k).cloned()
    }

    fn good() -> Vec<(&'static str, &'static str)> {
        vec![
            ("WAYPOINT_NCMEC_URL", "https://exttest.cybertip.org/ispws/"),
            ("WAYPOINT_NCMEC_USER", "operator-account"),
            ("WAYPOINT_NCMEC_PASSWORD_FILE", "/run/secrets/ncmec"),
            ("WAYPOINT_NCMEC_CONTACT_EMAIL", "legal@waypoint.test"),
        ]
    }

    fn read_ok(_: &str) -> std::io::Result<String> {
        Ok("Zq8vK2mT9xLw\n".into())
    }

    #[test]
    fn it_is_off_unless_the_address_is_set() {
        assert!(Settings::from_lookup(env(&[]), read_ok).unwrap().is_none());
        assert!(
            Settings::from_lookup(env(&[("WAYPOINT_NCMEC_URL", "  ")]), read_ok)
                .unwrap()
                .is_none()
        );
    }

    #[test]
    fn a_half_set_up_connection_is_refused_with_a_reason() {
        for (drop, why) in [
            ("WAYPOINT_NCMEC_USER", "WAYPOINT_NCMEC_USER"),
            ("WAYPOINT_NCMEC_PASSWORD_FILE", "PASSWORD_FILE"),
            ("WAYPOINT_NCMEC_CONTACT_EMAIL", "CONTACT_EMAIL"),
        ] {
            let pairs: Vec<_> = good().into_iter().filter(|(k, _)| *k != drop).collect();
            let err = Settings::from_lookup(env(&pairs), read_ok)
                .err()
                .expect(drop);
            assert!(err.contains(why), "{err}");
        }
    }

    #[test]
    fn only_https_or_a_loopback_test_address_is_accepted() {
        let mut p = good();
        p[0].1 = "http://report.cybertip.org/ispws";
        assert!(Settings::from_lookup(env(&p), read_ok).is_err());
        p[0].1 = "http://127.0.0.1.evil.example/ispws";
        assert!(Settings::from_lookup(env(&p), read_ok).is_err());
        for sneaky in [
            "http://localhost:80@evil.example/ispws",
            "http://127.0.0.1:1@evil.example",
            "http://user@127.0.0.1/ispws",
            "http://localhost.evil.example/ispws",
            "http://127.0.0.1:/ispws",
            "http://127.0.0.1:80x/ispws",
        ] {
            p[0].1 = sneaky;
            assert!(Settings::from_lookup(env(&p), read_ok).is_err(), "{sneaky}");
        }
        for fine in [
            "http://127.0.0.1:8080/ispws",
            "http://localhost/ispws",
            "http://localhost:9",
        ] {
            p[0].1 = fine;
            assert!(Settings::from_lookup(env(&p), read_ok).is_ok(), "{fine}");
        }
    }

    #[test]
    fn an_example_or_short_password_is_refused_and_a_trailing_newline_is_not_part_of_it() {
        assert!(Settings::from_lookup(env(&good()), |_| Ok("pswd123".into())).is_err());
        assert!(Settings::from_lookup(env(&good()), |_| Ok("short".into())).is_err());
        let s = Settings::from_lookup(env(&good()), read_ok)
            .unwrap()
            .unwrap();
        assert_eq!(s.password.as_str(), "Zq8vK2mT9xLw");
        assert_eq!(s.base, "https://exttest.cybertip.org/ispws");
    }

    #[test]
    fn markup_in_text_cannot_break_the_xml() {
        assert_eq!(
            esc("a<b>&\"'c\u{0}\u{7}d", 50),
            "a&lt;b&gt;&amp;&quot;&apos;cd"
        );
        assert_eq!(esc("abcdef", 3), "abc");
    }

    #[test]
    fn times_are_iso_utc() {
        assert_eq!(iso(0), "1970-01-01T00:00:00Z");
        assert_eq!(iso(1_700_000_000_000), "2023-11-14T22:13:20Z");
    }

    #[test]
    fn answers_are_read_and_codes_are_classified() {
        let r = parse_reply("<?xml version=\"1.0\"?><reportResponse><responseCode>0</responseCode><responseDescription>Success</responseDescription><reportId>4564654</reportId><fileId>b0754af766b426f2928a02c651ed4b99</fileId></reportResponse>").unwrap();
        assert_eq!(
            r,
            Reply {
                code: 0,
                report_id: Some(4564654),
                file_id: Some("b0754af766b426f2928a02c651ed4b99".into())
            }
        );
        assert!(parse_reply("<html>gateway</html>").is_none());
        assert!(matches!(classify(2000), Failure::Credentials(_)));
        assert!(matches!(classify(4100), Failure::Rejected(_)));
        assert!(matches!(classify(1000), Failure::Retry(_)));
        // A file id with markup in it is not accepted.
        assert!(parse_reply(
            "<reportResponse><responseCode>0</responseCode><fileId><x/></fileId></reportResponse>"
        )
        .unwrap()
        .file_id
        .is_none());
    }

    #[test]
    fn the_report_names_the_incident_the_reporter_and_what_was_not_viewed() {
        let s = Settings::from_lookup(env(&good()), read_ok)
            .unwrap()
            .unwrap();
        let m = Material {
            kind: "post".into(),
            item_id: "p-1".into(),
            incident_ms: 1_700_000_000_000,
            account_id: Some("acc-1".into()),
            username: Some("pat<&>".into()),
            public: false,
            files: vec![MaterialFile {
                name: "post.sealed".into(),
                bytes: vec![1],
                readable: false,
                stored_ms: 1_700_000_000_000,
            }],
            left_out: 2,
        };
        let x = report_xml(&s, &m, 1_800_000_000_000);
        for want in [
            "<incidentType>Child Pornography (possession, manufacture, and distribution)</incidentType>",
            "<incidentDateTime>2023-11-14T22:13:20Z</incidentDateTime>",
            "<email>legal@waypoint.test</email>",
            "<screenName>pat&lt;&amp;&gt;</screenName>",
            "No person at the provider has viewed",
            "cannot open them",
            "2 more files were left out",
        ] {
            assert!(x.contains(want), "missing {want}\n{x}");
        }
        // No item content and no secret appears.
        assert!(!x.contains("Zq8vK2mT9xLw") && !x.contains("operator-account"));
        let f = file_xml(77, "abc123", &m, &m.files[0]);
        assert!(
            f.contains("<fileViewedByEsp>false</fileViewedByEsp>")
                && f.contains("<publiclyAvailable>false</publiclyAvailable>")
        );
        // An incident time in the future is pulled into the past.
        let mut later = Material {
            incident_ms: 9_999_999_999_999,
            ..m
        };
        later.files.clear();
        assert!(report_xml(&s, &later, 1_800_000_000_000)
            .contains("<incidentDateTime>2027-01-15T07:59:59Z</incidentDateTime>"));
    }

    #[test]
    fn a_multipart_body_has_each_field_and_a_safe_file_name() {
        let b = String::from_utf8(multipart(
            "BND",
            &[("id", "42")],
            Some(("a\"b\r\nc.jpg", b"DATA")),
        ))
        .unwrap();
        assert!(b.contains("name=\"id\"\r\n\r\n42\r\n"));
        assert!(b.contains("filename=\"a_b__c.jpg\""));
        assert!(b.ends_with("DATA\r\n--BND--\r\n"));
    }
}
