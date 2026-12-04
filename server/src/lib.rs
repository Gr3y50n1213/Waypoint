//! Waypoint server (entry node): accounts and encrypted storage. It stores and relays
//! ciphertext only; no endpoint accepts or returns plaintext activity data (PLAN.md 1, 4).
//! Protocol: docs/api/account-protocol.md.

pub mod admin_web;
mod audience;
mod blobs;
mod clubs;
pub mod cluster;
pub mod cluster_net;
mod conversations;
pub mod cybertip;
pub mod cybertip_cases;
mod db;
pub mod deletions;
mod device_login;
mod devices;
mod dircache;
mod email;
mod export;
mod groups;
mod inbox;
mod interactions;
mod ledger;
mod limiter;
mod live;
pub mod maps;
mod media;
mod moderation;
mod netguard;
pub mod offsite;
pub mod ops;
pub mod passkeys;
mod photo;
mod photo_marks;
pub mod pool;
mod posts;
mod pow;
mod profiles;
pub mod push;
mod ratelimit;
pub mod relay;
mod room;
mod routes;
pub mod routing;
pub mod safety;
pub mod secret_check;
mod segments;
mod social;
mod terrain;
mod tiles;
mod versions;
mod young;

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard};
use waypoint_core::account::server::{LoginState, Setup};

pub use devices::clean_name as clean_device_name;
pub use routes::router;

/// Starts the moderation upkeep (moderation.rs): reports settle, child-safety holds lapse, and
/// suspensions from faded strikes lift, on time. With moderation off only reports settle.
pub fn start_moderation_upkeep(s: Arc<AppState>) {
    moderation::start_upkeep(s)
}

/// Drops internet addresses from memory once their count's window has ended (ratelimit.rs).
pub fn start_address_sweep(s: Arc<AppState>) {
    ratelimit::start_sweep(s)
}

/// Settings, from the environment (see `Config::from_env`).
#[derive(Clone, Debug)]
pub struct Config {
    /// Address to listen on, for example `127.0.0.1:8787`. Put a TLS proxy in front for
    /// anything beyond a local test.
    pub bind: String,
    /// Where the database and the server secret live.
    pub data_dir: PathBuf,
    /// Whether new accounts can be created.
    pub registration_open: bool,
    /// A password change needs a login at most this old (a stolen session alone is not enough).
    pub fresh_login_ms: u64,
    /// Most encrypted data one account may store, in bytes.
    pub quota_bytes: u64,
    /// How long a new device has to be approved after showing its QR code.
    pub pairing_ms: u64,
    /// The address people reach the server at, for example `https://waypoint.example.org`.
    /// Used in profile links and the manifest.
    pub public_url: Option<String>,
    /// Behind a Cloudflare Tunnel: the client's address is taken from Cloudflare's
    /// `CF-Connecting-IP` header for per-address limits. Off otherwise, because anyone could
    /// send that header.
    pub trust_cloudflare: bool,
    /// The request header that carries the client's address when the host runs its own front
    /// proxy (`WAYPOINT_CLIENT_IP_HEADER`, for example `x-real-ip` behind Caddy on a rented
    /// server, `deploy/docker-compose.vps.yml`). It wins over `trust_cloudflare`. Only safe when
    /// nothing but that proxy can reach the server.
    pub client_ip_header: Option<String>,
    /// Requests one client address may make per minute before it is slowed down. 0 turns the
    /// limit off (tests).
    pub requests_per_minute: u32,
    /// New accounts one address may make a day (`WAYPOINT_SIGNUPS_PER_DAY`, 5 by default; 0 is
    /// no limit), so one person cannot make accounts by the hundred.
    pub signups_per_day: u32,
    /// Zero bits of work asked before an account is made (`WAYPOINT_SIGNUP_POW_BITS`, 20 by
    /// default: about a million hashes, a second or two on a slow phone; 0 asks for none).
    pub signup_pow_bits: u32,
    /// Lower daily limits for accounts in their first three days (young.rs;
    /// `WAYPOINT_NEW_ACCOUNT_LIMITS`, on unless set to 0). Off in tests, whose accounts are all new.
    pub new_account_limits: bool,
    /// Moderation by weighted reports (moderation.rs, ADR 0028 and 0029): on unless
    /// `WAYPOINT_MODERATION=off`. Nobody reviews reports, so with it off they lead nowhere.
    pub moderation: bool,
    /// The score that blurs an item (`WAYPOINT_BLUR_AT`, 1.5) and the one that hides it
    /// (`WAYPOINT_HIDE_AT`, 3.0).
    pub blur_at: f64,
    pub hide_at: f64,
    /// Blurs, hides and their notices wait until a random moment within this long after the
    /// report that decided them (safety review L2), so the time does not point to who reported.
    /// An hour (`WAYPOINT_MODERATION_DELAY_MINUTES`, 60); 0 acts at once, as tests do.
    pub moderation_delay_ms: i64,
    /// Costly work one address may start an hour: new map squares to cut, new path data files to
    /// fetch, pairings (`WAYPOINT_NEW_SQUARES_PER_HOUR` 20, `WAYPOINT_NEW_PATHS_PER_HOUR` 6,
    /// `WAYPOINT_PAIRINGS_PER_HOUR` 20; 0 is no limit).
    pub new_squares_per_hour: u32,
    pub new_paths_per_hour: u32,
    pub pairings_per_hour: u32,
    /// Most bytes of path data kept (`WAYPOINT_ROUTING_STORAGE_GB`, 20 by default).
    pub routing_storage_bytes: u64,
    /// Most bytes all accounts may keep together, activities and media (`WAYPOINT_STORAGE_GB`,
    /// 100 by default), so the disk cannot be filled however many accounts there are.
    pub storage_total_bytes: u64,
    /// Map tiles, squares and path data per address per minute, counted apart from everything
    /// else (`WAYPOINT_TILES_PER_MINUTE`, 3000 by default; 0 is no limit).
    pub tiles_per_minute: u32,
    /// The push relay that holds Google's push credentials, and the secret to call it with.
    pub push_relay_url: Option<String>,
    pub push_relay_token: Option<String>,
    /// Lets push addresses be plain http or on a private network. Tests only.
    pub allow_private_push: bool,
    /// Sending email: an SMTP address such as `smtps://user:password@smtp.example.org:465`,
    /// and the From address. Email is off while either is missing.
    pub smtp_url: Option<String>,
    pub mail_from: Option<String>,
    /// Registration: "open", "invite" (needs an invite code) or "closed".
    pub registration: String,
    /// Where map squares are cut from: "auto" (the newest public Protomaps build), a URL of a
    /// PMTiles file, or a path to one on this computer. Map downloads are off while it is unset.
    pub map_source: Option<String>,
    /// The most detailed zoom level kept in a map square.
    pub map_max_zoom: u8,
    /// Off-site backup copies (offsite.rs): S3-compatible endpoint, bucket, the bucket-only API
    /// token, the backup key (64 hex characters) and how many days of copies to keep. Off while any
    /// of the first five is missing.
    pub offsite_endpoint: Option<String>,
    pub offsite_bucket: Option<String>,
    pub offsite_access_key: Option<String>,
    pub offsite_secret_key: Option<String>,
    pub offsite_key: Option<String>,
    pub offsite_keep_days: i64,
    /// Most bytes of map squares kept (`WAYPOINT_MAP_STORAGE_GB`, 20 by default). Past it, the
    /// rest of a block is no longer cut; squares a phone asks for still are.
    pub map_storage_bytes: u64,
    /// Whole map squares and path data files one address may fetch an hour
    /// (`WAYPOINT_MAP_FILES_PER_HOUR`, 60 by default; 0 is no limit).
    pub map_files_per_hour: u32,
    /// Where path data for routes that follow paths comes from (BRouter's public build by
    /// default; `WAYPOINT_ROUTING_SOURCE=off` turns it off). See routing.rs.
    pub routing_source: Option<String>,
    /// More Android signing certificates (SHA-256, "AB:CD:...") allowed to use passkeys for this
    /// server, besides the official app's (`WAYPOINT_ANDROID_CERTS`, comma-separated).
    pub android_app_certs: Vec<String>,
    /// Where topographic and satellite tiles come from: the base address of ArcGIS-style tile
    /// services (`WAYPOINT_TILE_SOURCE=usgs` for the US Geological Survey). Off while unset.
    pub tile_upstream: Option<String>,
    /// Satellite pictures for the rest of the world: a tile address with {z}, {x} and {y}
    /// (`WAYPOINT_WORLD_TILES`, on by default when a tile source is set: EOX Sentinel-2
    /// cloudless 2016, CC BY 4.0). Off while unset.
    pub world_imagery: Option<String>,
    /// Elevation for Terrain in the rest of the world, in the Terrarium encoding: a tile address
    /// with {z}, {x} and {y} (on with `world_imagery`: the open Terrain Tiles on AWS). The
    /// server draws hill shading and contour lines from it.
    pub world_elevation: Option<String>,
    /// Most photo and video bytes one account may keep in its posts (they arrive sealed).
    pub media_quota_bytes: u64,
    /// Most bytes one account may keep in posts, comments, messages, events and shared routes
    /// together (`WAYPOINT_WRITTEN_QUOTA_MB`), so no account can fill the disk for everyone.
    pub written_quota_bytes: u64,
    /// Where the owner's review page listens (`WAYPOINT_ADMIN_BIND`); off while unset. Publish it
    /// on this computer only, never through the tunnel.
    pub admin_bind: Option<String>,
    /// Whether locked copies of the server's backup go to storage nodes (`WAYPOINT_POOL=on`, ADR 0035).
    pub pool: bool,
}

impl Config {
    pub fn from_env() -> Self {
        Config {
            bind: std::env::var("WAYPOINT_BIND").unwrap_or_else(|_| "127.0.0.1:8787".into()),
            data_dir: std::env::var("WAYPOINT_DATA")
                .map(PathBuf::from)
                .unwrap_or_else(|_| PathBuf::from("data")),
            registration_open: std::env::var("WAYPOINT_REGISTRATION").as_deref() != Ok("closed"),
            fresh_login_ms: 5 * 60_000,
            quota_bytes: std::env::var("WAYPOINT_QUOTA_MB")
                .ok()
                .and_then(|v| v.parse::<u64>().ok())
                .unwrap_or(1024)
                * 1024
                * 1024,
            pairing_ms: 5 * 60_000,
            public_url: std::env::var("WAYPOINT_PUBLIC_URL")
                .ok()
                .map(|u| u.trim_end_matches('/').to_string())
                .filter(|u| !u.is_empty()),
            trust_cloudflare: std::env::var("WAYPOINT_TRUST_CLOUDFLARE")
                .map(|v| v == "1" || v.eq_ignore_ascii_case("true"))
                .unwrap_or(false),
            client_ip_header: client_ip_header(std::env::var("WAYPOINT_CLIENT_IP_HEADER").ok()),
            requests_per_minute: std::env::var("WAYPOINT_REQUESTS_PER_MINUTE")
                .ok()
                .and_then(|v| v.parse().ok())
                .unwrap_or(600),
            new_squares_per_hour: env_number("WAYPOINT_NEW_SQUARES_PER_HOUR", 20),
            new_paths_per_hour: env_number("WAYPOINT_NEW_PATHS_PER_HOUR", 6),
            pairings_per_hour: env_number("WAYPOINT_PAIRINGS_PER_HOUR", 20),
            routing_storage_bytes: u64::from(env_number("WAYPOINT_ROUTING_STORAGE_GB", 20))
                * 1_000_000_000,
            signup_pow_bits: env_number("WAYPOINT_SIGNUP_POW_BITS", 20)
                .min(waypoint_core::pow::MAX_BITS),
            new_account_limits: env_number("WAYPOINT_NEW_ACCOUNT_LIMITS", 1) != 0,
            moderation: !env_text("WAYPOINT_MODERATION")
                .is_some_and(|v| v.eq_ignore_ascii_case("off")),
            blur_at: env_float("WAYPOINT_BLUR_AT", 1.5),
            hide_at: env_float("WAYPOINT_HIDE_AT", 3.0),
            moderation_delay_ms: i64::from(env_number("WAYPOINT_MODERATION_DELAY_MINUTES", 60))
                * 60_000,
            signups_per_day: std::env::var("WAYPOINT_SIGNUPS_PER_DAY")
                .ok()
                .and_then(|v| v.parse().ok())
                .unwrap_or(5),
            storage_total_bytes: std::env::var("WAYPOINT_STORAGE_GB")
                .ok()
                .and_then(|v| v.parse::<u64>().ok())
                .unwrap_or(100)
                * 1_000_000_000,
            tiles_per_minute: std::env::var("WAYPOINT_TILES_PER_MINUTE")
                .ok()
                .and_then(|v| v.parse().ok())
                .unwrap_or(3000),
            push_relay_url: env_text("WAYPOINT_PUSH_RELAY_URL"),
            push_relay_token: env_text("WAYPOINT_PUSH_RELAY_TOKEN"),
            allow_private_push: false,
            smtp_url: env_text("WAYPOINT_SMTP_URL"),
            mail_from: env_text("WAYPOINT_MAIL_FROM"),
            // Safe by default: anything but an explicit "open" or "closed" (unset, a typo) asks
            // for an invite code, so a new server is never open to everyone by accident.
            registration: match std::env::var("WAYPOINT_REGISTRATION")
                .as_deref()
                .map(str::trim)
            {
                Ok("open") => "open".into(),
                Ok("closed") => "closed".into(),
                _ => "invite".into(),
            },
            map_source: env_text("WAYPOINT_MAP_SOURCE"),
            android_app_certs: env_text("WAYPOINT_ANDROID_CERTS")
                .map(|v| {
                    v.split(',')
                        .map(|c| c.trim().to_ascii_uppercase())
                        .filter(|c| !c.is_empty())
                        .collect()
                })
                .unwrap_or_default(),
            routing_source: match env_text("WAYPOINT_ROUTING_SOURCE").as_deref() {
                Some("off") => None,
                Some(v) => Some(v.to_string()),
                None => Some(routing::DEFAULT_SOURCE.to_string()),
            },
            map_max_zoom: std::env::var("WAYPOINT_MAP_MAX_ZOOM")
                .ok()
                .and_then(|v| v.parse().ok())
                .map(|z: u8| z.clamp(8, 16))
                .unwrap_or(14),
            offsite_endpoint: env_text("WAYPOINT_OFFSITE_ENDPOINT"),
            offsite_bucket: env_text("WAYPOINT_OFFSITE_BUCKET"),
            offsite_access_key: env_text("WAYPOINT_OFFSITE_ACCESS_KEY"),
            offsite_secret_key: env_text("WAYPOINT_OFFSITE_SECRET_KEY"),
            offsite_key: env_text("WAYPOINT_OFFSITE_KEY"),
            offsite_keep_days: i64::from(env_number("WAYPOINT_OFFSITE_KEEP_DAYS", 30)),
            map_storage_bytes: std::env::var("WAYPOINT_MAP_STORAGE_GB")
                .ok()
                .and_then(|v| v.parse::<u64>().ok())
                .unwrap_or(20)
                * 1_000_000_000,
            map_files_per_hour: std::env::var("WAYPOINT_MAP_FILES_PER_HOUR")
                .ok()
                .and_then(|v| v.parse().ok())
                .unwrap_or(60),
            tile_upstream: match env_text("WAYPOINT_TILE_SOURCE").as_deref() {
                Some("usgs") => Some(tiles::USGS.to_string()),
                Some(other) => Some(other.trim_end_matches('/').to_string()),
                None => None,
            },
            world_imagery: world_tiles().map(|_| tiles::WORLD_IMAGERY.to_string()),
            world_elevation: world_tiles().map(|_| tiles::WORLD_ELEVATION.to_string()),
            media_quota_bytes: std::env::var("WAYPOINT_MEDIA_QUOTA_MB")
                .ok()
                .and_then(|v| v.parse::<u64>().ok())
                .unwrap_or(2048)
                * 1024
                * 1024,
            written_quota_bytes: std::env::var("WAYPOINT_WRITTEN_QUOTA_MB")
                .ok()
                .and_then(|v| v.parse::<u64>().ok())
                .unwrap_or(256)
                * 1024
                * 1024,
            admin_bind: env_text("WAYPOINT_ADMIN_BIND"),
            pool: env_text("WAYPOINT_POOL").is_some_and(|v| v == "on"),
        }
    }

    /// Settings for tests: a given folder, everything else at test-friendly defaults.
    pub fn for_tests(data_dir: PathBuf) -> Self {
        Config {
            bind: "unused".into(),
            data_dir,
            registration_open: true,
            fresh_login_ms: 5 * 60_000,
            quota_bytes: 1 << 30,
            pairing_ms: 5 * 60_000,
            public_url: None,
            trust_cloudflare: false,
            client_ip_header: None,
            requests_per_minute: 0,
            signups_per_day: 0,
            signup_pow_bits: 0,
            new_account_limits: false,
            moderation: false,
            blur_at: 1.5,
            hide_at: 3.0,
            moderation_delay_ms: 0,
            new_squares_per_hour: 0,
            new_paths_per_hour: 0,
            pairings_per_hour: 0,
            routing_storage_bytes: u64::MAX,
            storage_total_bytes: u64::MAX,
            tiles_per_minute: 0,
            push_relay_url: None,
            push_relay_token: None,
            allow_private_push: true,
            smtp_url: None,
            mail_from: None,
            registration: "open".into(),
            map_source: None,
            routing_source: None,
            android_app_certs: Vec::new(),
            map_max_zoom: 14,
            map_storage_bytes: 20_000_000_000,
            map_files_per_hour: 0,
            offsite_endpoint: None,
            offsite_bucket: None,
            offsite_access_key: None,
            offsite_secret_key: None,
            offsite_key: None,
            offsite_keep_days: 30,
            tile_upstream: None,
            world_imagery: None,
            world_elevation: None,
            media_quota_bytes: 1 << 30,
            written_quota_bytes: 1 << 30,
            admin_bind: None,
            pool: false,
        }
    }
}

/// A whole-number setting from the environment, or its default.
fn env_float(name: &str, default: f64) -> f64 {
    std::env::var(name)
        .ok()
        .and_then(|v| v.trim().parse().ok())
        .filter(|v: &f64| v.is_finite() && *v > 0.0)
        .unwrap_or(default)
}

fn env_number(name: &str, default: u32) -> u32 {
    std::env::var(name)
        .ok()
        .and_then(|v| v.trim().parse().ok())
        .unwrap_or(default)
}

/// Terrain and Satellite outside the United States: on whenever a tile source is set, unless
/// `WAYPOINT_WORLD_TILES=off`.
fn world_tiles() -> Option<()> {
    let on = env_text("WAYPOINT_TILE_SOURCE").is_some();
    let off = env_text("WAYPOINT_WORLD_TILES").is_some_and(|v| v.eq_ignore_ascii_case("off"));
    (on && !off).then_some(())
}

fn env_text(name: &str) -> Option<String> {
    std::env::var(name)
        .ok()
        .map(|v| v.trim().to_string())
        .filter(|v| !v.is_empty())
}

#[derive(Debug)]
pub enum StartError {
    Io(std::io::Error),
    Db(rusqlite::Error),
    Secret(String),
    /// A secret given in the environment that is too weak to run with.
    Setting(String),
}

impl std::fmt::Display for StartError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            StartError::Io(e) => write!(f, "cannot use the data directory: {e}"),
            StartError::Db(e) => write!(f, "cannot open the database: {e}"),
            StartError::Secret(e) => write!(f, "cannot load the server secret: {e}"),
            StartError::Setting(e) => write!(f, "refusing a weak setting: {e}"),
        }
    }
}

impl std::error::Error for StartError {}

/// A login waiting for its second message.
pub(crate) struct Pending {
    pub state: LoginState,
    pub username: String,
    /// The account and password the login was started against (routes.rs `login_stamp`); none
    /// for a name no account has.
    pub account: Option<(String, Vec<u8>)>,
    pub created_ms: u64,
}

/// A recovery waiting for its second message: the recovery key was proven.
pub(crate) struct PendingRecovery {
    pub account_id: String,
    pub username: String,
    pub created_ms: u64,
}

/// How a pairing ended, kept until the new device collects it.
pub(crate) enum PairOutcome {
    Denied,
    Approved {
        account_id: String,
        username: String,
        session_token: String,
        session_expires_ms: u64,
        eph_pub: Vec<u8>,
        pq_ct: Vec<u8>,
        sealed: Vec<u8>,
    },
}

/// A new device waiting to be approved.
pub(crate) struct PendingPairing {
    pub device_name: String,
    /// The new device's public keys, as it sent them.
    pub bundle: Vec<u8>,
    /// SHA-256 of the poll token only the new device holds.
    pub poll_hash: Vec<u8>,
    pub expires_ms: u64,
    pub outcome: Option<PairOutcome>,
}

pub struct AppState {
    pub(crate) config: Config,
    /// The database, behind the cluster's lock: on a primary, what each holder changed goes into
    /// the write log when it lets go (cluster.rs). A single node, as today, records nothing.
    pub(crate) db: cluster::ClusterDb,
    pub(crate) setup: Setup,
    pub(crate) pending: Mutex<HashMap<String, Pending>>,
    pub(crate) recoveries: Mutex<HashMap<String, PendingRecovery>>,
    pub(crate) pairings: Mutex<HashMap<String, PendingPairing>>,
    /// Sign-ins by device key waiting for their signature.
    pub(crate) device_logins: Mutex<HashMap<String, device_login::PendingDeviceLogin>>,
    pub(crate) limiter: Mutex<limiter::Limiter>,
    /// Searches made in the current minute, per account: when the minute began, and how many.
    pub(crate) searches: Mutex<HashMap<String, (u64, u32)>>,
    /// Requests per client address in the current minute.
    pub(crate) rate: Mutex<ratelimit::Windows>,
    /// Map requests per address this minute, apart from everything else.
    pub(crate) tile_rate: Mutex<ratelimit::Windows>,
    /// Accounts made per address today (ratelimit::signups).
    pub(crate) signups: Mutex<ratelimit::Windows>,
    /// Sign-up challenges and the answers already used (pow.rs).
    pub(crate) pow: pow::Pow,
    /// Costly work started per address this hour (ratelimit::costly).
    pub(crate) costly: Mutex<ratelimit::Windows>,
    /// Whole map files sent per address this hour (ratelimit::map_files).
    pub(crate) map_files: Mutex<ratelimit::Windows>,
    /// What the server keeps in all, as last added up (room.rs): when, and how many bytes.
    pub(crate) total: Mutex<Option<(u64, u64)>>,
    /// The server's own identity keys: they sign its transparency manifest now, and requests to
    /// other servers when federation arrives.
    pub(crate) server_key: waypoint_core::identity::Identity,
    /// Hands account ids to the push worker, when one runs.
    pub(crate) push_tx: Mutex<Option<tokio::sync::mpsc::UnboundedSender<String>>>,
    /// Mail "sent" while the SMTP setting is the test outbox.
    pub outbox: Mutex<Vec<(String, String)>>,
    /// Map squares being cut for the app, and the newest public build found.
    pub(crate) maps: maps::Maps,
    /// The ledger's log and name key (this server is its sequencer).
    pub(crate) ledger: Mutex<ledger::Ledger>,
    /// This node's part in the cluster, once it has joined one (none: a single node).
    pub(crate) cluster: Mutex<Option<Arc<cluster_net::Net>>>,
    /// The chunks asked of storage nodes and not yet answered (pool/protocol.rs).
    pub(crate) pool_asked: pool::protocol::Asked,
}

impl AppState {
    /// This server's public identity (it signs ledger heads and the manifest).
    pub fn server_public(&self) -> waypoint_core::identity::PublicIdentity {
        self.server_key.public()
    }

    /// Hides or shows an item with a verdict signed by this node (the host's command line).
    pub fn set_hidden(&self, kind: &str, id: &str, hidden: bool) -> Result<(), String> {
        safety::set_hidden(&lock(&self.db), &self.server_key, kind, id, hidden)
    }

    /// For the host: deletes an account as deleting it in the app would (a member found to be
    /// under 18, or an account the terms close), and notes it so that restoring an older backup
    /// deletes it again.
    pub fn delete_account(&self, username: &str) -> Result<(), String> {
        let id = {
            let db = lock(&self.db);
            if cluster::is_copy(&db.0).map_err(|e| e.to_string())? {
                return Err("this server is a copy: delete the account on the primary".into());
            }
            safety::account_id(&db, username)?
        };
        // Noted first: a deletion cut short is then finished when the server next starts, and a
        // restore of an older backup repeats it.
        deletions::note(&self.config, &id, now_ms())
            .map_err(|e| format!("nothing was deleted, it could not be noted: {e}"))?;
        devices::remove_account(self, &id)
            .map_err(|e| format!("not fully deleted ({e}); run this again"))
    }

    /// Runs `f` with the database, for the host's command-line tools.
    pub fn with_db<T>(&self, f: impl FnOnce(&db::Db) -> T) -> T {
        f(&lock(&self.db))
    }
}

impl AppState {
    /// Opens (or creates) the database and the server secret in `config.data_dir`.
    pub fn open(config: Config) -> Result<Arc<Self>, StartError> {
        if let Some(why) = config
            .push_relay_token
            .as_deref()
            .and_then(|t| secret_check::weakness(t, 32))
        {
            return Err(StartError::Setting(format!(
                "WAYPOINT_PUSH_RELAY_TOKEN: {why}"
            )));
        }
        std::fs::create_dir_all(&config.data_dir).map_err(StartError::Io)?;
        let db = db::Db::open(&config.data_dir.join(ops::DB_FILE)).map_err(StartError::Db)?;
        let setup = load_or_create_setup(&config.data_dir.join(ops::SECRET_FILE))?;
        let server_key = waypoint_core::identity::Identity::from_seed(&*load_or_create_seed(
            &config.data_dir.join(ops::SERVER_KEY_FILE),
            "server key",
        )?);
        let name_key = waypoint_core::names::NameKey::from_secret(&*load_or_create_seed(
            &config.data_dir.join(ops::NAME_KEY_FILE),
            "name key",
        )?)
        .map_err(|_| StartError::Secret("the name key is not valid".into()))?;
        let ledger = ledger::Ledger::load(&db, name_key).map_err(StartError::Db)?;
        let state = Arc::new(AppState {
            config,
            db: cluster::ClusterDb::new(db),
            setup,
            pending: Mutex::new(HashMap::new()),
            recoveries: Mutex::new(HashMap::new()),
            pairings: Mutex::new(HashMap::new()),
            device_logins: Mutex::new(HashMap::new()),
            limiter: Mutex::new(limiter::Limiter::default()),
            searches: Mutex::new(HashMap::new()),
            rate: Mutex::new(ratelimit::Windows::default()),
            tile_rate: Mutex::new(ratelimit::Windows::default()),
            signups: Mutex::new(ratelimit::Windows::default()),
            pow: pow::Pow::new(),
            costly: Mutex::new(ratelimit::Windows::default()),
            map_files: Mutex::new(ratelimit::Windows::default()),
            total: Mutex::new(None),
            server_key,
            push_tx: Mutex::new(None),
            outbox: Mutex::new(Vec::new()),
            maps: maps::Maps::new(),
            ledger: Mutex::new(ledger),
            cluster: Mutex::new(None),
            pool_asked: Default::default(),
        });
        // A restore brings back accounts deleted since its backup: they go again, before anyone
        // is served (deletions.rs).
        match deletions::apply(&state) {
            Ok(0) => {}
            Ok(n) => eprintln!("waypoint-server: deleted {n} account(s) that were deleted before"),
            Err(e) => return Err(StartError::Setting(e)),
        }
        Ok(state)
    }
}

/// Locks a mutex even if another request panicked while holding it; the data is still valid.
/// Something held one request at a time: a plain mutex, or the database (whose guard also writes
/// the cluster's log when it lets go).
pub(crate) trait Lockable {
    type Guard<'a>
    where
        Self: 'a;
    fn guard(&self) -> Self::Guard<'_>;
}

impl<T> Lockable for Mutex<T> {
    type Guard<'a>
        = MutexGuard<'a, T>
    where
        T: 'a;
    fn guard(&self) -> MutexGuard<'_, T> {
        self.lock().unwrap_or_else(|e| e.into_inner())
    }
}

pub(crate) fn lock<L: Lockable + ?Sized>(m: &L) -> L::Guard<'_> {
    m.guard()
}

impl AppState {
    /// Makes this node the cluster's primary for `term`: from now on every write is numbered in
    /// the write log (plan-d3.md). For the cluster's own wiring and its tests.
    pub fn cluster_primary(&self, term: i64) -> Result<(), String> {
        self.db.make_primary(term)
    }

    /// Joins a cluster as its primary for `term`, sending the log to `peers` (url, public key);
    /// a write is answered once a majority holds it, waiting at most `wait_ms`.
    pub fn cluster_join_primary(
        self: &Arc<Self>,
        term: i64,
        peers: Vec<(String, waypoint_core::identity::PublicIdentity)>,
        wait_ms: u64,
    ) -> Result<(), String> {
        let peers = peers
            .into_iter()
            .map(|(url, key)| cluster_net::Peer { url, key })
            .collect();
        cluster_net::join(
            self,
            cluster_net::Role::Primary { term, peers },
            std::time::Duration::from_millis(wait_ms),
        )
    }

    /// Joins a cluster as a copy of the primary at `url` (which signs with `key`).
    pub fn cluster_join_copy(
        self: &Arc<Self>,
        url: String,
        key: waypoint_core::identity::PublicIdentity,
    ) -> Result<(), String> {
        cluster_net::join(
            self,
            cluster_net::Role::Copy {
                primary: cluster_net::Peer { url, key },
            },
            std::time::Duration::from_secs(10),
        )
    }

    /// What this node holds of the cluster: `(term, seq, promised term, is a copy)`; None: it was
    /// never in one.
    pub fn cluster_status(&self) -> Result<Option<(i64, i64, i64, bool)>, String> {
        let db = lock(&self.db);
        let err = |e: rusqlite::Error| e.to_string();
        if !cluster::installed(&db.0).map_err(err)? {
            return Ok(None);
        }
        let (term, seq) = cluster::applied(&db.0).map_err(err)?;
        Ok(Some((
            term,
            seq,
            cluster::promised(&db.0).map_err(err)?,
            cluster::is_copy(&db.0).map_err(err)?,
        )))
    }

    /// Takes this database out of a cluster for good (`WAYPOINT_CLUSTER=single`).
    pub fn cluster_uninstall(&self) -> Result<(), String> {
        cluster::uninstall(&lock(&self.db).0).map_err(|e| e.to_string())
    }

    /// Leaves the cluster (the senders stop).
    pub fn cluster_leave(self: &Arc<Self>) {
        cluster_net::leave(self);
    }

    /// On a node that copies the primary: applies its next log entry (in order, all or nothing).
    pub fn cluster_apply(
        &self,
        term: i64,
        seq: i64,
        prev_term: i64,
        changeset: &[u8],
    ) -> Result<(), String> {
        let db = lock(&self.db);
        if !cluster::installed(&db.0).map_err(|e| e.to_string())? {
            cluster::init(&db.0).map_err(|e| e.to_string())?;
        }
        cluster::apply(&db.0, term, seq, prev_term, changeset, now_ms() as i64)
            .map_err(|e| format!("{e:?}"))
    }

    /// The write log after `seq`, oldest first: `(term, seq, changeset)`.
    pub fn cluster_log(&self, after: i64, limit: i64) -> Result<Vec<(i64, i64, Vec<u8>)>, String> {
        cluster::since(&lock(&self.db).0, after, limit).map_err(|e| e.to_string())
    }
}

pub(crate) fn now_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

/// The server's OPAQUE secret is created once and kept. Losing it makes every account's
/// password file unusable, so it is written carefully and never regenerated over an existing file.
fn load_or_create_setup(path: &Path) -> Result<Setup, StartError> {
    match std::fs::read(path) {
        Ok(bytes) => Setup::from_bytes(&bytes).map_err(|_| {
            StartError::Secret(format!(
                "{} exists but is not a valid server secret; refusing to replace it",
                path.display()
            ))
        }),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            let setup = Setup::generate();
            let tmp = path.with_extension("tmp");
            write_private(&tmp, &setup.to_bytes()).map_err(StartError::Io)?;
            std::fs::rename(&tmp, path).map_err(StartError::Io)?;
            Ok(setup)
        }
        Err(e) => Err(StartError::Io(e)),
    }
}

/// A 32-byte secret seed (the server key, the name key), made once and kept like the OPAQUE
/// secret: never regenerated over an existing file.
fn load_or_create_seed(
    path: &Path,
    what: &str,
) -> Result<zeroize::Zeroizing<[u8; 32]>, StartError> {
    match std::fs::read(path) {
        Ok(bytes) => {
            let seed: [u8; 32] = bytes.as_slice().try_into().map_err(|_| {
                StartError::Secret(format!(
                    "{} exists but is not a {what}; refusing to replace it",
                    path.display()
                ))
            })?;
            Ok(zeroize::Zeroizing::new(seed))
        }
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            let mut seed = zeroize::Zeroizing::new([0u8; 32]);
            getrandom::fill(&mut seed[..])
                .map_err(|_| StartError::Secret("random number generator failed".into()))?;
            let tmp = path.with_extension("tmp");
            write_private(&tmp, &seed[..]).map_err(StartError::Io)?;
            std::fs::rename(&tmp, path).map_err(StartError::Io)?;
            Ok(seed)
        }
        Err(e) => Err(StartError::Io(e)),
    }
}

#[cfg(unix)]
pub(crate) fn write_private(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    use std::io::Write;
    use std::os::unix::fs::OpenOptionsExt;
    let mut f = std::fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(path)?;
    f.write_all(bytes)
}

#[cfg(not(unix))]
pub(crate) fn write_private(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    std::fs::write(path, bytes)
}

/// A header name from `WAYPOINT_CLIENT_IP_HEADER`: letters, digits and dashes only, lower case;
/// anything else is ignored (the server then uses the connection's own address).
pub fn client_ip_header(v: Option<String>) -> Option<String> {
    v.map(|v| v.trim().to_ascii_lowercase()).filter(|v| {
        !v.is_empty() && v.len() <= 64 && v.chars().all(|c| c.is_ascii_alphanumeric() || c == '-')
    })
}

impl Config {
    /// The header the client's address is read from, if any: the host's own proxy's, else
    /// Cloudflare's when the server sits behind it.
    pub fn client_address_header(&self) -> Option<&str> {
        self.client_ip_header
            .as_deref()
            .or(self.trust_cloudflare.then_some("cf-connecting-ip"))
    }
}
