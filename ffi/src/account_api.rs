//! Account steps for the app (docs/api/account-protocol.md). The phone does all the secret work
//! here in Rust; the app only carries the messages to and from the server. Passwords, the
//! export key, the recovery key and the master key never leave this module except for the one
//! thing the person must see: a new recovery key's text.
//!
//! A step that needs the result of an earlier one keeps its state under a flow number. The
//! master key stays in memory after a login or recovery, for the sync step that comes next; it
//! is not written to disk here.

use base64::engine::general_purpose::STANDARD as B64;
use base64::Engine;
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::sync::{Mutex, MutexGuard};
use waypoint_core::account::{self, client};
use waypoint_core::crypto::SecretKey;
use waypoint_core::envelope::{self, Scope};
use waypoint_core::identity::{self, Identity, PublicIdentity};
use waypoint_core::keys;
use waypoint_core::media;
use waypoint_core::notes;
use waypoint_core::pairing::{self, Approval, Joiner, PairError};
use waypoint_core::passkey::{PasskeyError, PasskeySecret};
use waypoint_core::recovery::{RecoveryError, RecoveryKey};
use waypoint_core::signed;
use zeroize::Zeroizing;

type R = Result<Value, String>;

/// Flows kept at once. A person is only ever in one; the cap stops a stuck app from growing it.
const MAX_FLOWS: usize = 8;

enum Step {
    Pair(Box<Joiner>),
    Register(client::RegisterStart),
    Login(Box<client::LoginStart>),
    LoggedIn {
        export_key: Zeroizing<Vec<u8>>,
    },
    Recover {
        key: RecoveryKey,
        reg: client::RegisterStart,
    },
}

struct Flow {
    password: Zeroizing<Vec<u8>>,
    step: Step,
}

struct State {
    next: u64,
    flows: BTreeMap<u64, Flow>,
    master: Option<SecretKey>,
    /// The account's identity keys, once created or opened. Used to sign and to open what
    /// followers are sent.
    identity: Option<Identity>,
    /// The account [identity] belongs to.
    identity_account: Option<String>,
    /// Group keys opened or made this session, by (scope, epoch). Never written to disk: the
    /// phone can always open them again from its own envelopes on the server.
    groups: BTreeMap<(String, u64), SecretKey>,
}

static STATE: Mutex<State> = Mutex::new(State {
    next: 1,
    flows: BTreeMap::new(),
    master: None,
    identity: None,
    identity_account: None,
    groups: BTreeMap::new(),
});

fn state() -> MutexGuard<'static, State> {
    STATE.lock().unwrap_or_else(|e| e.into_inner())
}

/// This account's own public keys, from the identity opened on this phone with its master key.
/// Never from the server: a server that could name "your" keys would be sent every key you seal
/// to yourself, and could have its own envelopes taken for yours (review 2026-12-01, core 1).
fn own_public(s: &State, account: &str) -> Result<PublicIdentity, String> {
    let id = s.identity.as_ref().ok_or("no_identity")?;
    if s.identity_account.as_deref() != Some(account) {
        return Err("wrong_account".into());
    }
    Ok(id.public())
}

fn text<'a>(a: &'a Value, k: &str) -> Result<&'a str, String> {
    a.get(k)
        .and_then(Value::as_str)
        .ok_or_else(|| format!("missing text argument '{k}'"))
}

fn bytes(a: &Value, k: &str) -> Result<Vec<u8>, String> {
    B64.decode(text(a, k)?)
        .map_err(|_| "bad_message".to_string())
}

fn flow_id(a: &Value) -> Result<u64, String> {
    a.get("flow")
        .and_then(Value::as_u64)
        .ok_or_else(|| "missing flow".to_string())
}

fn name(a: &Value) -> Result<String, String> {
    account::normalize_username(text(a, "username")?).ok_or_else(|| "bad_username".to_string())
}

fn password(a: &Value) -> Result<Zeroizing<Vec<u8>>, String> {
    let p = text(a, "password")?;
    if p.is_empty() {
        return Err("empty_password".into());
    }
    Ok(Zeroizing::new(p.as_bytes().to_vec()))
}

fn pair_error(e: PairError) -> String {
    match e {
        PairError::CommitmentMismatch => "commitment_mismatch",
        PairError::Malformed => "bad_pairing",
        PairError::Open => "pairing_unreadable",
        PairError::Random => "random",
    }
    .into()
}

fn hex_of(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// A pairing value of exactly `N` bytes, in hex.
fn unhex<const N: usize>(s: &str) -> Result<[u8; N], String> {
    if s.len() != 2 * N || !s.is_ascii() {
        return Err("bad_pairing".into());
    }
    let mut out = [0u8; N];
    for (i, b) in out.iter_mut().enumerate() {
        *b = u8::from_str_radix(&s[i * 2..i * 2 + 2], 16).map_err(|_| "bad_pairing")?;
    }
    Ok(out)
}

/// A base64url argument (as WebAuthn writes ids and PRF results), padding optional.
fn url_bytes(a: &Value, k: &str) -> Result<Vec<u8>, String> {
    base64::engine::general_purpose::URL_SAFE_NO_PAD
        .decode(text(a, k)?.trim_end_matches('='))
        .map_err(|_| "bad_message".to_string())
}

fn passkey_error(e: PasskeyError) -> String {
    match e {
        PasskeyError::NoSecret => "passkey_no_secret",
        PasskeyError::WrongKey => "passkey_wrong_key",
        PasskeyError::Random => "random",
    }
    .into()
}

fn recovery_error(e: RecoveryError) -> String {
    match e {
        RecoveryError::BadText => "bad_recovery_text",
        RecoveryError::WrongKey => "wrong_recovery_key",
        RecoveryError::Random => "random",
    }
    .into()
}

fn add(s: &mut State, flow: Flow) -> u64 {
    if s.flows.len() >= MAX_FLOWS {
        if let Some(oldest) = s.flows.keys().next().copied() {
            s.flows.remove(&oldest);
        }
    }
    let id = s.next;
    s.next += 1;
    s.flows.insert(id, flow);
    id
}

fn take(s: &mut State, a: &Value) -> Result<Flow, String> {
    s.flows
        .remove(&flow_id(a)?)
        .ok_or_else(|| "flow_expired".to_string())
}

/// Runs `f` with the master key and the identity keys together (one lock), or fails with
/// `no_master_key` or `no_identity`.
pub(crate) fn with_keys<T>(
    f: impl FnOnce(&SecretKey, &Identity) -> Result<T, String>,
) -> Result<T, String> {
    let s = state();
    let master = s.master.as_ref().ok_or("no_master_key")?;
    let id = s.identity.as_ref().ok_or("no_identity")?;
    f(master, id)
}

/// Runs `f` with the account's identity keys, or fails with `no_identity` when they are not open.
pub(crate) fn with_identity<T>(
    f: impl FnOnce(&Identity) -> Result<T, String>,
) -> Result<T, String> {
    let s = state();
    let id = s.identity.as_ref().ok_or("no_identity")?;
    f(id)
}

/// Runs `f` with the account's master key, or fails with `no_master_key` when none is open.
pub(crate) fn with_master<T>(f: impl FnOnce(&SecretKey) -> Result<T, String>) -> Result<T, String> {
    let s = state();
    let master = s.master.as_ref().ok_or("no_master_key")?;
    f(master)
}

pub fn handle(method: &str, a: &Value) -> R {
    match method {
        // Creating an account, or choosing a new password while signed in.
        // The work a server asks before it makes an account (`waypoint_core::pow`): the first
        // number that answers `challenge` with `bits` zero bits. Refused above the core's limit.
        "account_pow_solve" => {
            let challenge = bytes(a, "challenge")?;
            let bits = a
                .get("bits")
                .and_then(Value::as_u64)
                .ok_or("missing bits")?;
            let bits = u32::try_from(bits).map_err(|_| "pow_too_hard")?;
            let nonce = waypoint_core::pow::solve(&challenge, bits).ok_or("pow_too_hard")?;
            Ok(json!({"nonce": nonce}))
        }
        "account_register_begin" => {
            let pw = password(a)?;
            let r = client::register_start(&pw).map_err(|e| e.to_string())?;
            let message = B64.encode(&r.message);
            let flow = add(
                &mut state(),
                Flow {
                    password: pw,
                    step: Step::Register(r),
                },
            );
            Ok(json!({"flow": flow, "message": message}))
        }
        "account_register_finish" => {
            let user = name(a)?;
            let server = bytes(a, "message")?;
            let f = take(&mut state(), a)?;
            let Step::Register(r) = f.step else {
                return Err("flow_expired".into());
            };
            let done = r
                .finish(&f.password, user.as_bytes(), &server)
                .map_err(|_| "bad_message".to_string())?;
            let mut out = json!({"message": B64.encode(&done.message)});
            // Changing the password also needs the master key wrapped under the new password.
            if let Some(id) = a.get("account_id").and_then(Value::as_str) {
                let s = state();
                let master = s.master.as_ref().ok_or("no_master_key")?;
                let bundle = keys::wrap(master, &done.export_key, id).map_err(|e| e.to_string())?;
                out["key_bundle"] = json!(B64.encode(bundle));
            }
            Ok(out)
        }

        "account_login_begin" => {
            let pw = password(a)?;
            let r = client::login_start(&pw).map_err(|e| e.to_string())?;
            let message = B64.encode(&r.message);
            let flow = add(
                &mut state(),
                Flow {
                    password: pw,
                    step: Step::Login(Box::new(r)),
                },
            );
            Ok(json!({"flow": flow, "message": message}))
        }
        "account_login_finish" => {
            let user = name(a)?;
            let server = bytes(a, "message")?;
            let id = flow_id(a)?;
            let f = take(&mut state(), a)?;
            let Step::Login(r) = f.step else {
                return Err("flow_expired".into());
            };
            // A wrong password is found here, on the phone, so nothing more is sent.
            let done = r
                .finish(&f.password, user.as_bytes(), &server)
                .map_err(|_| "login_failed".to_string())?;
            let message = B64.encode(&done.message);
            let mut s = state();
            s.flows.insert(
                id,
                Flow {
                    password: f.password,
                    step: Step::LoggedIn {
                        export_key: done.export_key,
                    },
                },
            );
            Ok(json!({"message": message}))
        }
        // After the server accepted the login: open the stored key bundle, or make one for a
        // new account. Returns the new bundle to upload, or null when one already existed.
        "account_unlock" => {
            let account_id = text(a, "account_id")?;
            let mut s = state();
            let f = take(&mut s, a)?;
            let Step::LoggedIn { export_key } = f.step else {
                return Err("flow_expired".into());
            };
            match a.get("bundle").and_then(Value::as_str) {
                Some(b) => {
                    let raw = B64.decode(b).map_err(|_| "bad_message".to_string())?;
                    let master = keys::unlock(&export_key, account_id, &raw)
                        .map_err(|_| "unlock_failed".to_string())?;
                    s.master = Some(master);
                    Ok(json!({"bundle": null}))
                }
                None => {
                    let (bundle, master) =
                        keys::create(&export_key, account_id).map_err(|e| e.to_string())?;
                    s.master = Some(master);
                    Ok(json!({"bundle": B64.encode(bundle)}))
                }
            }
        }

        // A recovery key for the signed-in account: its text to show, and what the server stores.
        "account_recovery_new" => {
            let account_id = text(a, "account_id")?;
            let s = state();
            let master = s.master.as_ref().ok_or("no_master_key")?;
            let rk = RecoveryKey::generate().map_err(recovery_error)?;
            let bundle = rk.wrap(master, account_id).map_err(recovery_error)?;
            Ok(json!({
                "text": rk.to_text(),
                "bundle": B64.encode(bundle),
                "check": B64.encode(rk.check_value()),
            }))
        }
        // Checks that typed groups match the key just shown.
        "account_recovery_matches" => {
            let want = RecoveryKey::from_text(text(a, "text")?).map_err(recovery_error)?;
            let got = RecoveryKey::from_text(text(a, "typed")?).map_err(recovery_error)?;
            Ok(json!({"same": want.auth_token()[..] == got.auth_token()[..]}))
        }

        // Adding this phone to an account without the password: it makes fresh keys and a QR code.
        "account_pair_begin" => {
            let joiner = Joiner::generate().map_err(pair_error)?;
            let bundle = B64.encode(joiner.public());
            let commitment = hex_of(&joiner.commitment());
            let flow = add(
                &mut state(),
                Flow {
                    password: Zeroizing::new(Vec::new()),
                    step: Step::Pair(Box::new(joiner)),
                },
            );
            Ok(json!({"flow": flow, "bundle": bundle, "commitment": commitment}))
        }
        // The text for the QR code once the server has given a pairing id. It carries the new
        // phone's secret, which stays with this flow and leaves by camera only.
        "account_pair_qr" => {
            let pair_id = text(a, "pair_id")?;
            let id = flow_id(a)?;
            let s = state();
            let Some(Step::Pair(joiner)) = s.flows.get(&id).map(|f| &f.step) else {
                return Err("flow_expired".into());
            };
            let code = joiner.qr_text(pair_id);
            Ok(json!({"text": code}))
        }
        // Reads a scanned code, on the phone that is already signed in.
        "account_pair_parse" => {
            let code = pairing::parse_qr(text(a, "text")?).map_err(pair_error)?;
            Ok(json!({
                "pair_id": code.pairing_id,
                "commitment": hex_of(&code.commitment),
                // None from a new phone with an older app.
                "secret": code.secret.map(|s| hex_of(&s)),
            }))
        }
        // The signed-in phone approves: checks the new phone's keys against the QR code and
        // seals the master key to it, bound to the code's secret when it has one.
        "account_pair_approve" => {
            let commitment = unhex::<32>(text(a, "commitment")?)?;
            let secret = a
                .get("secret")
                .and_then(Value::as_str)
                .map(unhex::<{ pairing::SECRET_LEN }>)
                .transpose()?;
            let bundle = bytes(a, "bundle")?;
            let (account_id, pair_id) = (text(a, "account_id")?, text(a, "pair_id")?);
            let s = state();
            let master = s.master.as_ref().ok_or("no_master_key")?;
            let approval = match &secret {
                Some(code) => pairing::approve_with_secret(
                    master,
                    account_id,
                    pair_id,
                    &bundle,
                    &commitment,
                    code,
                ),
                None => pairing::approve(master, account_id, pair_id, &bundle, &commitment),
            }
            .map_err(pair_error)?;
            Ok(json!({
                "eph_pub": B64.encode(approval.eph_pub),
                "pq_ct": B64.encode(&approval.pq_ct),
                "sealed": B64.encode(&approval.sealed),
            }))
        }
        // The new phone opens the answer and now holds the master key.
        "account_pair_finish" => {
            let mut s = state();
            let f = take(&mut s, a)?;
            let Step::Pair(joiner) = f.step else {
                return Err("flow_expired".into());
            };
            let eph: [u8; 32] = bytes(a, "eph_pub")?
                .try_into()
                .map_err(|_| "bad_message".to_string())?;
            let approval = Approval {
                eph_pub: eph,
                pq_ct: bytes(a, "pq_ct")?,
                sealed: bytes(a, "sealed")?,
            };
            let master = joiner
                .accept(text(a, "account_id")?, text(a, "pair_id")?, &approval)
                .map_err(pair_error)?;
            s.master = Some(master);
            Ok(json!({}))
        }

        // Forgotten password.
        "account_recover_begin" => {
            let pw = password(a)?;
            let key = RecoveryKey::from_text(text(a, "recovery_text")?).map_err(recovery_error)?;
            let r = client::register_start(&pw).map_err(|e| e.to_string())?;
            let out = json!({
                "auth": B64.encode(&key.auth_token()[..]),
                "message": B64.encode(&r.message),
            });
            let flow = add(
                &mut state(),
                Flow {
                    password: pw,
                    step: Step::Recover { key, reg: r },
                },
            );
            Ok(json!({"flow": flow, "auth": out["auth"], "message": out["message"]}))
        }
        "account_recover_finish" => {
            let user = name(a)?;
            let account_id = text(a, "account_id")?;
            let server = bytes(a, "message")?;
            let old_bundle = bytes(a, "bundle")?;
            let f = take(&mut state(), a)?;
            let Step::Recover { key, reg } = f.step else {
                return Err("flow_expired".into());
            };
            let master = key
                .unlock(account_id, &old_bundle)
                .map_err(recovery_error)?;
            let done = reg
                .finish(&f.password, user.as_bytes(), &server)
                .map_err(|_| "bad_message".to_string())?;
            let key_bundle =
                keys::wrap(&master, &done.export_key, account_id).map_err(|e| e.to_string())?;
            // The old key was shown to the server once, so a new one replaces it.
            let fresh = RecoveryKey::generate().map_err(recovery_error)?;
            let recovery_bundle = fresh.wrap(&master, account_id).map_err(recovery_error)?;
            let out = json!({
                "message": B64.encode(&done.message),
                "key_bundle": B64.encode(key_bundle),
                "recovery_bundle": B64.encode(recovery_bundle),
                "recovery_check": B64.encode(fresh.check_value()),
                "recovery_text": fresh.to_text(),
            });
            state().master = Some(master);
            Ok(out)
        }

        // ---- passkeys (core/src/passkey.rs, ADR 0012) ----

        // Seals the open master key with a passkey's PRF secret: what the server keeps with it.
        "account_passkey_wrap" => {
            let account_id = text(a, "account_id")?;
            let credential = url_bytes(a, "credential_id")?;
            let secret = PasskeySecret::from_prf(&url_bytes(a, "prf")?).map_err(passkey_error)?;
            let s = state();
            let master = s.master.as_ref().ok_or("no_master_key")?;
            let bundle = secret
                .wrap(master, account_id, &credential)
                .map_err(passkey_error)?;
            Ok(json!({"bundle": B64.encode(bundle)}))
        }
        // After a passkey sign-in: opens the bundle the server returned with the same secret.
        "account_passkey_unlock" => {
            let account_id = text(a, "account_id")?;
            let credential = url_bytes(a, "credential_id")?;
            let bundle = bytes(a, "bundle")?;
            let secret = PasskeySecret::from_prf(&url_bytes(a, "prf")?).map_err(passkey_error)?;
            let master = secret
                .unlock(account_id, &credential, &bundle)
                .map_err(passkey_error)?;
            state().master = Some(master);
            Ok(json!({}))
        }

        // Signing out: forget everything held in memory.
        "account_forget" => {
            let mut s = state();
            s.flows.clear();
            s.master = None;
            s.identity = None;
            s.identity_account = None;
            s.groups.clear();
            drop(s);
            crate::archive::forget_import_index();
            crate::ledger_api::forget();
            Ok(json!({}))
        }
        // For the Android layer only (it keeps the key in the Keystore across restarts); the app
        // screens are not allowed to call these two.
        "account_master_export" => {
            let s = state();
            let master = s.master.as_ref().ok_or("no_master_key")?;
            let hex: String = master
                .as_bytes()
                .iter()
                .map(|b| format!("{b:02x}"))
                .collect();
            Ok(json!({"hex": hex}))
        }
        "account_master_import" => {
            let h = text(a, "hex")?;
            if h.len() != 64 || !h.is_ascii() {
                return Err("bad_message".into());
            }
            let mut k = [0u8; 32];
            for (i, b) in k.iter_mut().enumerate() {
                *b = u8::from_str_radix(&h[i * 2..i * 2 + 2], 16).map_err(|_| "bad_message")?;
            }
            state().master = Some(SecretKey::from_bytes(k));
            Ok(json!({}))
        }
        "account_has_master" => Ok(json!({"has": state().master.is_some()})),

        // ---- identity keys (core/src/identity.rs) ----

        // Makes this account's identity keys and returns what to publish: the public keys, the
        // signed claim, and the seed sealed under the master key. Keeps the identity open.
        "account_identity_create" => {
            let account_id = text(a, "account_id")?.to_string();
            let username = name(a)?;
            let mut s = state();
            let master = s.master.as_ref().ok_or("no_master_key")?;
            let id = Identity::generate().map_err(|e| e.to_string())?;
            let sealed = id.seal(master, &account_id).map_err(|e| e.to_string())?;
            let claim = id
                .claim(&account_id, &username)
                .map_err(|e| e.to_string())?;
            let public = id.public();
            let fp = public.fingerprint();
            s.identity = Some(id);
            s.identity_account = Some(account_id);
            Ok(json!({
                "public": B64.encode(public.as_bytes()),
                "claim": B64.encode(claim),
                "sealed": B64.encode(sealed),
                "fingerprint": identity::fingerprint_hex(&fp),
                "words": identity::fingerprint_words(&fp),
            }))
        }
        // Opens the identity kept on the server (another device made it). Refuses when the opened
        // keys are not the published ones.
        "account_identity_open" => {
            let account_id = text(a, "account_id")?;
            let sealed = bytes(a, "sealed")?;
            let published =
                PublicIdentity::from_bytes(&bytes(a, "public")?).map_err(|_| "bad_identity")?;
            let mut s = state();
            let master = s.master.as_ref().ok_or("no_master_key")?;
            let id =
                Identity::open(master, account_id, &sealed).map_err(|_| "identity_unreadable")?;
            if id.public() != published {
                return Err("identity_mismatch".into());
            }
            let fp = published.fingerprint();
            s.identity = Some(id);
            s.identity_account = Some(account_id.to_string());
            Ok(json!({
                "fingerprint": identity::fingerprint_hex(&fp),
                "words": identity::fingerprint_words(&fp),
            }))
        }
        "account_identity_open_now" => Ok(json!({"open": state().identity.is_some()})),
        // This account's own published keys and claim, from the identity open on this phone.
        "account_identity_mine" => {
            let account_id = text(a, "account_id")?;
            let username = name(a)?;
            let s = state();
            let public = own_public(&s, account_id)?;
            let id = s.identity.as_ref().ok_or("no_identity")?;
            let claim = id.claim(account_id, &username).map_err(|e| e.to_string())?;
            Ok(json!({
                "account_id": account_id,
                "public": B64.encode(public.as_bytes()),
                "claim": B64.encode(claim),
            }))
        }
        // Someone else's published keys: checks them and their claim, and gives the fingerprint
        // to compare with a scanned code or a remembered one.
        // A new club's own identity keys (PLAN.md 6.3): the club's id is their fingerprint, so it
        // stays the same wherever the club is hosted. The private half is sealed under the master
        // key (bound to the club's id) for the founder to keep; the public half goes to the server.
        "account_club_new" => {
            let s = state();
            let master = s.master.as_ref().ok_or("no_master_key")?;
            let id = Identity::generate().map_err(|e| e.to_string())?;
            let public = id.public();
            let club_id = identity::fingerprint_hex(&public.fingerprint());
            let sealed = id
                .seal(master, &format!("club/{club_id}"))
                .map_err(|e| e.to_string())?;
            Ok(json!({
                "club_id": club_id,
                "public": B64.encode(public.as_bytes()),
                "sealed": B64.encode(sealed),
            }))
        }
        // ---- group keys (core/src/envelope.rs): followers, clubs, conversations ----

        // A new random key for a scope's next epoch, kept in memory for sealing.
        "account_group_new" => {
            let scope = text(a, "scope")?.to_string();
            let epoch = a
                .get("epoch")
                .and_then(Value::as_u64)
                .ok_or("missing epoch")?;
            let key = envelope::new_group_key().map_err(|e| e.to_string())?;
            state().groups.insert((scope, epoch), key);
            Ok(json!({}))
        }
        // Opens an envelope addressed to this account, checking who sealed it.
        "account_group_open" => {
            let scope = text(a, "scope")?.to_string();
            let epoch = a
                .get("epoch")
                .and_then(Value::as_u64)
                .ok_or("missing epoch")?;
            let me = text(a, "account_id")?;
            let from = text(a, "sender_account_id")?;
            let env = bytes(a, "envelope")?;
            let mut s = state();
            // Sealed by this account: only this phone's own keys count, whatever was listed.
            let sender = if from == me {
                own_public(&s, me)?
            } else {
                PublicIdentity::from_bytes(&bytes(a, "sender_public")?)
                    .map_err(|_| "bad_identity")?
            };
            let id = s.identity.as_ref().ok_or("no_identity")?;
            let sc = Scope {
                name: &scope,
                epoch,
                sender_account: from,
                recipient_account: me,
            };
            let key = envelope::open_from(id, &sender, &sc, &env).map_err(|e| match e {
                envelope::EnvelopeError::BadSignature => "envelope_not_signed".to_string(),
                _ => "envelope_unreadable".to_string(),
            })?;
            s.groups.insert((scope, epoch), key);
            Ok(json!({}))
        }
        // Forgets every key of a scope held in memory (a live share that ended: nothing more is
        // sealed or opened under it; review A6).
        "account_group_forget" => {
            let scope = text(a, "scope")?;
            let mut s = state();
            let before = s.groups.len();
            s.groups.retain(|(name, _), _| name != scope);
            Ok(json!({"forgotten": before - s.groups.len()}))
        }
        "account_group_has" => {
            let scope = text(a, "scope")?.to_string();
            let epoch = a
                .get("epoch")
                .and_then(Value::as_u64)
                .ok_or("missing epoch")?;
            Ok(json!({"has": state().groups.contains_key(&(scope, epoch))}))
        }
        // Seals the scope's key for this epoch to each recipient, after checking each one's
        // published keys and claim. Recipients whose keys do not check out are left out and
        // named in `refused`.
        "account_group_seal" => {
            let scope = text(a, "scope")?.to_string();
            let epoch = a
                .get("epoch")
                .and_then(Value::as_u64)
                .ok_or("missing epoch")?;
            let me = text(a, "account_id")?;
            let list = a
                .get("recipients")
                .and_then(Value::as_array)
                .ok_or("missing recipients")?;
            let s = state();
            let id = s.identity.as_ref().ok_or("no_identity")?;
            let key = s
                .groups
                .get(&(scope.clone(), epoch))
                .ok_or("no_group_key")?;
            let mut envelopes = Vec::new();
            let mut refused = Vec::new();
            for r in list {
                let username = r
                    .get("username")
                    .and_then(Value::as_str)
                    .ok_or("missing username")?;
                let account = r
                    .get("account_id")
                    .and_then(Value::as_str)
                    .ok_or("missing account id")?;
                let checked = (|| -> Result<PublicIdentity, String> {
                    // Yourself: your own keys, whatever was listed for you.
                    if account == me {
                        return own_public(&s, me);
                    }
                    let public = PublicIdentity::from_bytes(&bytes(r, "public")?)
                        .map_err(|_| "bad_identity")?;
                    let name = account::normalize_username(username).ok_or("bad_username")?;
                    public
                        .verify_claim(account, &name, &bytes(r, "claim")?)
                        .map_err(|_| "bad_identity")?;
                    Ok(public)
                })();
                let Ok(public) = checked else {
                    refused.push(username.to_string());
                    continue;
                };
                let sc = Scope {
                    name: &scope,
                    epoch,
                    sender_account: me,
                    recipient_account: account,
                };
                let env = envelope::seal_to(id, &public, &sc, key).map_err(|e| e.to_string())?;
                envelopes.push(json!({"username": username, "envelope": B64.encode(env)}));
            }
            Ok(json!({"envelopes": envelopes, "refused": refused}))
        }
        // Seals a post, comment or message body under the scope's key for this epoch, bound to the
        // item's id, so it cannot be moved to another item, scope or epoch.
        "account_content_seal" => {
            let scope = text(a, "scope")?.to_string();
            let epoch = a
                .get("epoch")
                .and_then(Value::as_u64)
                .ok_or("missing epoch")?;
            let plain = Zeroizing::new(bytes(a, "body")?);
            let s = state();
            let key = s
                .groups
                .get(&(scope.clone(), epoch))
                .ok_or("no_group_key")?;
            let sealed = envelope::seal_content(key, &scope, epoch, text(a, "item")?, &plain)
                .map_err(|e| e.to_string())?;
            Ok(json!({"sealed": B64.encode(sealed)}))
        }
        "account_content_open" => {
            let scope = text(a, "scope")?.to_string();
            let epoch = a
                .get("epoch")
                .and_then(Value::as_u64)
                .ok_or("missing epoch")?;
            let sealed = bytes(a, "sealed")?;
            let s = state();
            let key = s
                .groups
                .get(&(scope.clone(), epoch))
                .ok_or("no_group_key")?;
            let plain = envelope::open_content(key, &scope, epoch, text(a, "item")?, &sealed)
                .map_err(|_| "content_unreadable")?;
            Ok(json!({"body": B64.encode(plain)}))
        }
        // Something only this account's own devices may read (core/src/own.rs).
        "account_own_seal" => {
            let plain = Zeroizing::new(bytes(a, "body")?);
            let (account, purpose) = (text(a, "account_id")?, text(a, "purpose")?);
            let sealed = with_master(|m| {
                waypoint_core::own::seal(m, account, purpose, &plain).map_err(|e| format!("{e:?}"))
            })?;
            Ok(json!({"sealed": B64.encode(sealed)}))
        }
        "account_own_open" => {
            let sealed = bytes(a, "sealed")?;
            let (account, purpose) = (text(a, "account_id")?, text(a, "purpose")?);
            let plain = with_master(|m| {
                waypoint_core::own::open(m, account, purpose, &sealed)
                    .map_err(|_| "own_unreadable".to_string())
            })?;
            Ok(json!({"body": B64.encode(&plain[..])}))
        }
        // Signs an item this account publishes, with the exact message in core/src/signed.rs.
        "account_sign" => {
            let (label, message) = signed_message(a)?;
            let s = state();
            let id = s.identity.as_ref().ok_or("no_identity")?;
            let sig = id.sign(label, &message).map_err(|e| e.to_string())?;
            Ok(json!({"signature": B64.encode(sig)}))
        }
        // A name or title cleaned the way the server keeps it, so it can be signed as kept.
        "account_clean_text" => {
            let raw = a
                .get("text")
                .and_then(Value::as_str)
                .ok_or("missing text")?;
            let max = a
                .get("max")
                .and_then(Value::as_u64)
                .map(|m| m as usize)
                .unwrap_or(waypoint_core::text::MAX_NAME);
            Ok(json!({"text": waypoint_core::text::clean_text(raw, max)}))
        }
        // A version stamp for an item (plan-d2.md, D2.3): `item` holds the same fields as for
        // `account_sign`; `version` and `parent` (a comment's post, an effort's segment) go with it.
        "account_stamp" => {
            let item = a.get("item").ok_or("missing item")?;
            let (_, message) = signed_message(item)?;
            let kind = text(item, "kind")?;
            let version = a
                .get("version")
                .and_then(Value::as_u64)
                .ok_or("missing version")?;
            let parent = a.get("parent").and_then(Value::as_str).unwrap_or("");
            let m = signed::version_stamp(kind, text(item, "id")?, parent, version, &message);
            let s = state();
            let id = s.identity.as_ref().ok_or("no_identity")?;
            let sig = id
                .sign(signed::VERSION_LABEL, &m)
                .map_err(|e| e.to_string())?;
            Ok(json!({"stamp": B64.encode(sig)}))
        }
        // ---- follows the server cannot see (plan-d4-follows.md) ----

        // A new random mailbox ID.
        "account_note_mailbox" => {
            Ok(json!({"mailbox": notes::new_mailbox().map_err(|e| e.to_string())?}))
        }
        // A note to someone (follow request, unfollow, mailbox hand-over), signed by this
        // account and sealed to their published keys (checked against their claim first).
        "account_note_seal" => {
            let to =
                PublicIdentity::from_bytes(&bytes(a, "public")?).map_err(|_| "bad_identity")?;
            let to_account = text(a, "to_account")?;
            let to_name = name(a)?;
            to.verify_claim(to_account, &to_name, &bytes(a, "claim")?)
                .map_err(|_| "bad_identity")?;
            let kind = match text(a, "kind")? {
                "follow_request" => notes::Kind::FollowRequest,
                "unfollow" => notes::Kind::Unfollow,
                "mailbox" => notes::Kind::Mailbox,
                _ => return Err("bad kind".into()),
            };
            let note = notes::Note {
                kind,
                from_account: text(a, "account_id")?.to_string(),
                from_username: text(a, "from_username")?.to_string(),
                to_account: to_account.to_string(),
                mailbox: text(a, "mailbox")?.to_string(),
                sent_ms: a
                    .get("sent_ms")
                    .and_then(Value::as_i64)
                    .ok_or("missing sent_ms")?,
            };
            let s = state();
            let me = s.identity.as_ref().ok_or("no_identity")?;
            let sealed = notes::seal(me, &to, &note).map_err(|e| e.to_string())?;
            Ok(json!({"note": B64.encode(sealed)}))
        }
        // Opens a note left for this account; checking who sent it is `account_note_check`.
        "account_note_open" => {
            let sealed = bytes(a, "note")?;
            let now = a
                .get("now_ms")
                .and_then(Value::as_i64)
                .ok_or("missing now_ms")?;
            let s = state();
            let me = s.identity.as_ref().ok_or("no_identity")?;
            let (n, sig) =
                notes::open(me, text(a, "account_id")?, &sealed, now).map_err(|e| e.to_string())?;
            let kind = match n.kind {
                notes::Kind::FollowRequest => "follow_request",
                notes::Kind::Unfollow => "unfollow",
                notes::Kind::Mailbox => "mailbox",
            };
            Ok(json!({
                "kind": kind,
                "from_account": n.from_account,
                "from_username": n.from_username,
                "to_account": n.to_account,
                "mailbox": n.mailbox,
                "sent_ms": n.sent_ms,
                "signature": B64.encode(sig),
            }))
        }
        // Whether an opened note was signed by the keys its sender published (with their claim
        // to that account and name).
        "account_note_check" => {
            let from =
                PublicIdentity::from_bytes(&bytes(a, "public")?).map_err(|_| "bad_identity")?;
            let from_account = text(a, "from_account")?;
            let from_name =
                account::normalize_username(text(a, "from_username")?).ok_or("bad_username")?;
            if from
                .verify_claim(from_account, &from_name, &bytes(a, "claim")?)
                .is_err()
            {
                return Ok(json!({"ok": false}));
            }
            let kind = match text(a, "kind")? {
                "follow_request" => notes::Kind::FollowRequest,
                "unfollow" => notes::Kind::Unfollow,
                "mailbox" => notes::Kind::Mailbox,
                _ => return Ok(json!({"ok": false})),
            };
            let n = notes::Note {
                kind,
                from_account: from_account.to_string(),
                from_username: text(a, "from_username")?.to_string(),
                to_account: text(a, "to_account")?.to_string(),
                mailbox: text(a, "mailbox")?.to_string(),
                sent_ms: a
                    .get("sent_ms")
                    .and_then(Value::as_i64)
                    .ok_or("missing sent_ms")?,
            };
            Ok(json!({"ok": notes::check(&from, &n, &bytes(a, "signature")?).is_ok()}))
        }
        // The feed token from a follower key held in memory (`scope`, `epoch`): the token to show,
        // and for the owner, its hash signed to publish.
        "account_feed_token" => {
            let scope = text(a, "scope")?.to_string();
            let epoch = a
                .get("epoch")
                .and_then(Value::as_u64)
                .ok_or("missing epoch")?;
            let s = state();
            let key = s.groups.get(&(scope, epoch)).ok_or("no_group_key")?;
            let token = notes::feed_token(key);
            let hash = notes::token_hash(&token);
            let mut out = json!({"token": B64.encode(token), "hash": B64.encode(hash)});
            if let (Some(owner), Some(me)) = (
                a.get("owner_account").and_then(Value::as_str),
                s.identity.as_ref(),
            ) {
                let sig = me
                    .sign(
                        notes::TOKEN_LABEL,
                        &notes::token_message(owner, epoch, &hash),
                    )
                    .map_err(|e| e.to_string())?;
                out["signature"] = json!(B64.encode(sig));
            }
            Ok(out)
        }
        // A signed deletion of an item.
        "account_sign_deletion" => {
            let version = a
                .get("version")
                .and_then(Value::as_u64)
                .ok_or("missing version")?;
            let parent = a.get("parent").and_then(Value::as_str).unwrap_or("");
            let m = signed::deletion(text(a, "kind")?, text(a, "id")?, parent, version);
            let s = state();
            let id = s.identity.as_ref().ok_or("no_identity")?;
            let sig = id
                .sign(signed::DELETE_LABEL, &m)
                .map_err(|e| e.to_string())?;
            Ok(json!({"signature": B64.encode(sig)}))
        }
        // Checks someone's signature on an item against their published keys.
        "account_verify" => {
            let (label, message) = signed_message(a)?;
            let public =
                PublicIdentity::from_bytes(&bytes(a, "public")?).map_err(|_| "bad_identity")?;
            let ok = public
                .verify(label, &message, &bytes(a, "signature")?)
                .is_ok();
            Ok(json!({"ok": ok}))
        }
        "account_identity_check" => {
            let public =
                PublicIdentity::from_bytes(&bytes(a, "public")?).map_err(|_| "bad_identity")?;
            let claim = bytes(a, "claim")?;
            let username = name(a)?;
            public
                .verify_claim(text(a, "account_id")?, &username, &claim)
                .map_err(|_| "bad_identity")?;
            let fp = public.fingerprint();
            Ok(json!({
                "fingerprint": identity::fingerprint_hex(&fp),
                "words": identity::fingerprint_words(&fp),
            }))
        }
        // A photo or video for a post, file to file so large videos never pass through JSON: a
        // fresh key per item (returned for the post body), bound to the item id.
        "account_media_seal" => {
            let item = text(a, "item")?;
            let plain =
                Zeroizing::new(std::fs::read(text(a, "in")?).map_err(|_| "media_read_failed")?);
            let (key, sealed) = media::seal(item, &plain).map_err(|e| e.to_string())?;
            std::fs::write(text(a, "out")?, &sealed).map_err(|_| "media_write_failed")?;
            Ok(json!({"key": B64.encode(key.as_bytes()), "size": sealed.len()}))
        }
        // Blanks the location, camera and dates in a video the phone made, in place.
        "account_media_scrub_mp4" => {
            let path = text(a, "path")?;
            let mut v = std::fs::read(path).map_err(|_| "media_read_failed")?;
            let r = media::scrub_mp4(&mut v).map_err(|e| e.to_string())?;
            std::fs::write(path, &v).map_err(|_| "media_write_failed")?;
            Ok(json!({"boxes": r.boxes, "times": r.times}))
        }
        "account_media_open" => {
            let item = text(a, "item")?;
            let key = Zeroizing::new(bytes(a, "key")?);
            let sealed = std::fs::read(text(a, "in")?).map_err(|_| "media_read_failed")?;
            let plain =
                Zeroizing::new(media::open(item, &key, &sealed).map_err(|e| e.to_string())?);
            std::fs::write(text(a, "out")?, &plain[..]).map_err(|_| "media_write_failed")?;
            Ok(json!({"size": plain.len()}))
        }
        m if m.starts_with("account_ledger_") || m.starts_with("account_device_") => {
            crate::ledger_api::handle(m, a)
        }
        other => Err(format!("unknown method '{other}'")),
    }
}

/// A line as `[[lat, lon], ...]`.
fn points(a: &Value) -> Result<Vec<[f64; 2]>, String> {
    let list = a
        .get("points")
        .and_then(Value::as_array)
        .ok_or("missing points")?;
    list.iter()
        .map(|p| {
            let p = p.as_array().filter(|p| p.len() == 2).ok_or("bad_message")?;
            match (p[0].as_f64(), p[1].as_f64()) {
                (Some(lat), Some(lon)) => Ok([lat, lon]),
                _ => Err("bad_message".to_string()),
            }
        })
        .collect()
}

/// The label and exact message for a signed item: `kind` is post, comment, message, effort (a
/// segment time), entry (challenge progress), or (owner signatures) segment, route, challenge
/// or event.
fn signed_message(a: &Value) -> Result<(&'static [u8], Vec<u8>), String> {
    let count = |k: &str| {
        a.get(k)
            .and_then(Value::as_u64)
            .ok_or_else(|| format!("missing {k}"))
    };
    let whole = |k: &str| {
        a.get(k)
            .and_then(Value::as_i64)
            .ok_or_else(|| format!("missing {k}"))
    };
    let opt_text = |k: &str| a.get(k).and_then(Value::as_str).unwrap_or("");
    match text(a, "kind")? {
        // Owner signatures (plan-d2.md, D2.2).
        "segment" => {
            return Ok((
                signed::SEGMENT_LABEL,
                signed::segment(
                    text(a, "id")?,
                    text(a, "name")?,
                    text(a, "sport")?,
                    &points(a)?,
                ),
            ))
        }
        "route" => {
            return Ok((
                signed::ROUTE_LABEL,
                signed::public_route(
                    text(a, "id")?,
                    text(a, "name")?,
                    text(a, "sport")?,
                    &bytes(a, "body")?,
                    &points(a)?,
                ),
            ))
        }
        "challenge" => {
            let sealed = match opt_text("title_sealed") {
                "" => Vec::new(),
                t => B64.decode(t).map_err(|_| "bad_message".to_string())?,
            };
            return Ok((
                signed::CHALLENGE_LABEL,
                signed::challenge(
                    text(a, "id")?,
                    opt_text("title"),
                    &sealed,
                    a.get("title_epoch").and_then(Value::as_u64).unwrap_or(0),
                    text(a, "challenge_kind")?,
                    opt_text("sport"),
                    whole("target")?,
                    whole("starts_ms")?,
                    whole("ends_ms")?,
                    opt_text("club_id"),
                ),
            ));
        }
        "event" => {
            return Ok((
                signed::EVENT_LABEL,
                signed::event(
                    text(a, "id")?,
                    text(a, "audience")?,
                    count("epoch")?,
                    whole("starts_ms")?,
                    whole("ends_ms")?,
                    &bytes(a, "body")?,
                ),
            ))
        }
        "effort" => {
            return Ok((
                signed::EFFORT_LABEL,
                signed::effort(
                    text(a, "id")?,
                    text(a, "segment_id")?,
                    count("elapsed_ms")?,
                    text(a, "day")?,
                ),
            ))
        }
        "entry" => {
            return Ok((
                signed::ENTRY_LABEL,
                signed::challenge_entry(
                    text(a, "challenge_id")?,
                    count("value")?,
                    count("updated_ms")?,
                ),
            ))
        }
        _ => {}
    }
    let epoch = a
        .get("epoch")
        .and_then(Value::as_u64)
        .ok_or("missing epoch")?;
    let body = bytes(a, "body")?;
    match text(a, "kind")? {
        "post" => Ok((
            signed::POST_LABEL,
            signed::post(
                text(a, "id")?,
                text(a, "post_kind")?,
                text(a, "audience")?,
                epoch,
                &body,
            ),
        )),
        "comment" => Ok((
            signed::COMMENT_LABEL,
            signed::comment(text(a, "id")?, text(a, "post_id")?, epoch, &body),
        )),
        "message" => Ok((
            signed::MESSAGE_LABEL,
            signed::chat_message(text(a, "id")?, text(a, "conversation_id")?, epoch, &body),
        )),
        _ => Err("bad_message".into()),
    }
}
